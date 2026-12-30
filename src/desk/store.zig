//! rex's state, held once: each host's connection with the outcomes of the replies owners wait on, its sessions, views, listed blocks and block facts, and the order the hosts are listed in (the one owner of it, `host_order`, which Settings writes), and which listed hosts have been up on any run, and the host keys what nom keeps of a host is kept by, and each host's handle for this run.
//! Building block: The store.
const std = @import("std");
const api = @import("../rex/api.zig");
const data = @import("../rex/data.zig");
const control = @import("../rex/control.zig");
const rex = @import("../rex/host.zig");
const endpoint = @import("../rex/endpoint.zig");
const ssh_tunnel = @import("../rex/ssh_tunnel.zig");
const keymap = @import("keymap.zig");
const shortcuts = @import("shortcuts.zig");
const prompts = @import("prompts.zig");
const os = @import("../os.zig");
const stats = @import("../stats.zig");
const watch = @import("../watch.zig");
const log = @import("../log.zig");
const failure = @import("failure.zig");
const status = @import("status.zig");
const hosts = @import("hosts.zig");
const rex_audio = @import("../rex/audio.zig");

pub const FactKind = enum { title, process, pwd, program_status, tunnel, audio, ports };
pub const StatusEvent = enum { program_status_changed, program_status_removed, progress_report };
pub const Move = struct { host: *Host, block: api.BlockId, before: Facts.State, now: Facts.State };

/// A session's list asked of rex. The list carries no revision and rex may
/// answer two asks in either order (rex's API reference, "Order of Requests"), so
/// one is out per session: a change said meanwhile marks it, and its answer
/// asks again.
pub const Listing = struct { session: api.SessionId, again: bool = false };

pub const Purpose = union(enum) {
    none,
    attach: api.SessionId,
    session_list,
    /// Refresh Sessions: the list, and every session's view and blocks.
    refresh,
    view: api.SessionId,
    list_blocks: Listing,
    hosts_list,
    keymap,
    /// A host's keymap without the recorded shortcuts, asked for first so
    /// that its own removals are worked out from it, then asked again.
    keymap_beneath,
    fact: struct { block: api.BlockId, kind: FactKind },
    reply: Reply,
    act: failure.Act,
    ticket: api.BlockId,
    client_list,
    /// The Server page's server.version, asked once per server process.
    server_version,
    creators,
    plugins,
    probe,
    check: struct { serial: u32, part: CheckPart },
    relay: Relay,
    key: KeyCall,
};

/// Who waits on replies (Store.open): a token of its own, never a tab,
/// window or block id, since rex reuses those.
pub const Owner = enum(u32) { _ };

pub const Reply = struct { owner: Owner, act: ?failure.Act = null };

pub const Item = struct {
    kind: Kind,
    name: ?[]const u8 = null,
    mime: ?[]const u8 = null,
    size: ?u64 = null,
    path: ?[]const u8 = null,

    pub const Kind = enum { file, directory };

    pub fn called(self: Item) []const u8 {
        return self.name orelse std.fs.path.basename(self.path orelse "");
    }
};

/// A reply's outcome, queued on its host until the window reads it: rex's
/// answer, its failure with rex's message, or lost when the connection
/// ended first. id is the call's request id, its ticket.
pub const Outcome = struct {
    owner: Owner,
    id: u64,
    result: union(enum) { ok: []u8, failed: []u8, lost },

    pub fn ok(self: Outcome) bool {
        return self.result == .ok;
    }

    pub fn text(self: Outcome) []const u8 {
        return switch (self.result) {
            .ok, .failed => |t| t,
            .lost => "",
        };
    }

    pub fn deinit(self: Outcome, a: std.mem.Allocator) void {
        switch (self.result) {
            .ok, .failed => |t| a.free(t),
            .lost => {},
        }
    }
};

pub const Relay = struct { from: *Host, gen: u64, call_id: []u8 };

/// A key sent as client.key: only its failure comes back, naming the
/// session it went to and the key.
pub const KeyCall = struct {
    session: api.SessionId,
    lua: bool,
    buf: [48]u8 = undefined,
    len: u8 = 0,

    pub fn of(session: api.SessionId, text: []const u8, lua: bool) KeyCall {
        var k: KeyCall = .{ .session = session, .lua = lua, .len = @intCast(@min(text.len, 48)) };
        @memcpy(k.buf[0..k.len], text[0..k.len]);
        return k;
    }

    pub fn label(self: *const KeyCall) []const u8 {
        return self.buf[0..self.len];
    }
};

pub const Server = struct { name: []const u8, id: []const u8 };

/// The stats overlay's probe of rex: server.version, one at a time.
pub const Probe = struct {
    /// The outstanding probe's send; 0 for none.
    sent_ns: u64 = 0,
    rtt_ns: ?u64 = null,

    fn answered(self: *Probe, rx_ns: u64) void {
        if (self.sent_ns == 0) return;
        self.rtt_ns = rx_ns -| self.sent_ns;
        self.sent_ns = 0;
    }
};

pub const CheckPart = enum { version, modes, process, format };

/// rex's side of Check Pane as its answers arrive. The format text is held
/// only until the window has hashed it.
pub const RexCheck = struct {
    serial: u32 = 0,
    sent_ns: u64 = 0,
    done: std.EnumSet(CheckPart) = .empty,
    version_ns: ?u64 = null,
    sync: ?bool = null,
    alternate: ?bool = null,
    /// The foreground process's executable name, and the program's exit.
    process: Method = .{},
    exit_code: ?i64 = null,
    text: ?[]u8 = null,
    too_large: bool = false,

    pub fn complete(self: *const RexCheck) bool {
        return self.done.eql(.full);
    }
};

/// One record of a host's traffic, stamped with the host thread's receipt
/// where there is one.
pub const Record = struct {
    at_ns: u64,
    kind: Kind,
    /// The method, the event's type, or the down reason.
    name: Method = .{},
    ms: u32 = 0,
    bytes: u32 = 0,

    pub const Kind = enum(u8) { call, answer, failed, event, up, down };
};

const typed_exit_ns = 2 * std.time.ns_per_s;

/// A host's last 256 records, on the main thread.
pub const Ring = struct {
    items: [256]Record = undefined,
    added: usize = 0,

    pub fn add(self: *Ring, r: Record) void {
        self.items[self.added % self.items.len] = r;
        self.added += 1;
    }

    /// The records held, oldest first, in two runs.
    pub fn held(self: *const Ring) [2][]const Record {
        const n = self.items.len;
        if (self.added <= n) return .{ self.items[0..self.added], &.{} };
        const at = self.added % n;
        return .{ self.items[at..], self.items[0..at] };
    }
};

pub const Session = struct { id: api.SessionId, label: []u8 };

pub const Login = struct {
    text: []u8,
    since_ns: u64,
    told: bool = false,

    const max_lines = 10;
    const max_characters = 2000;

    fn newest(text: []const u8) []const u8 {
        var rest = text;
        while (std.mem.indexOfScalar(u8, rest, '\n')) |end| {
            const characters = std.unicode.utf8CountCodepoints(rest) catch rest.len;
            if (std.mem.countScalar(u8, rest, '\n') < max_lines and characters <= max_characters) break;
            rest = rest[end + 1 ..];
        }
        return rest;
    }
};

pub const Question = struct { serial: u32, address: []const u8, asks: hosts.Asks, why: ssh_tunnel.Why, asked_ns: u64, text: []u8, told: bool = false };

fn plainLines(a: std.mem.Allocator, text: []const u8, blank_lines: enum { kept, dropped }) ![]u8 {
    const buf = try a.alloc(u8, text.len + 1);
    defer a.free(buf);
    var end: usize = 0;
    var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (lines.next()) |line| {
        const plain = status.plain(buf[end..], line);
        if (blank_lines == .dropped and looksBlank(plain)) continue;
        end += plain.len;
        buf[end] = '\n';
        end += 1;
    }
    return a.dupe(u8, buf[0..end -| 1]);
}

fn looksBlank(line: []const u8) bool {
    var each = (std.unicode.Utf8View.init(line) catch return false).iterator();
    while (each.nextCodepoint()) |ch| switch (ch) {
        ' ', 0xa0, 0xad, 0x34f, 0x61c, 0x115f, 0x1160, 0x1680, 0x180b...0x180f, 0x2000...0x200a, 0x202f, 0x205f, 0x2065, 0x206a...0x206f, 0x2800, 0x3000, 0x3164, 0xfe00...0xfe0f, 0xffa0, 0xfff0, 0x1d173, 0xe0000...0xe0fff => {},
        else => return false,
    };
    return true;
}

pub const HeldView = struct {
    arena: std.heap.ArenaAllocator,
    view: api.View = undefined,
    before: ?*HeldView = null,

    pub fn settle(self: *HeldView, a: std.mem.Allocator) void {
        if (self.before) |b| freeHeld(a, b);
        self.before = null;
    }
};

const ViewSlot = struct {
    held: ?*HeldView = null,
    want: u64 = 0,
};

const HeldPlugins = struct {
    arena: std.heap.ArenaAllocator,
    status: api.ServerStatus = .{},
};

pub const HeldListed = struct {
    arena: std.heap.ArenaAllocator,
    blocks: []const api.ListedBlock = &.{},
};

pub const Facts = struct {
    title: []u8 = &.{},
    process: []u8 = &.{},
    argv0: []u8 = &.{},
    cwd: []u8 = &.{},
    pwd: []u8 = &.{},
    home: []u8 = &.{},
    /// A tunnel block's tunnel.info, its strings owned; null until it answers.
    tunnel: ?api.TunnelInfo = null,
    /// The owner the block had when tunnel.info was last asked: a change
    /// asks again, so last_owner follows it.
    asked_owner: ?api.ClientId = null,
    audio: []u8 = &.{},
    audio_seq: u64 = 0,
    ports: []u8 = &.{},
    ports_seq: u64 = 0,
    seeded: bool = false,
    /// The name of the process that set the title; empty when rex couldn't tell.
    title_owner: []u8 = &.{},
    status: std.ArrayList(Status) = .empty,
    /// This connection's program_status answer has landed (or failed): the
    /// records held are what the block reports, the baseline its moves start
    /// from.
    status_known: bool = false,
    /// Status events that came ahead of the answer, waiting for it.
    held: std.ArrayList(Held) = .empty,
    /// The last OSC 9;4 progress report; null after remove.
    osc94: ?Osc94 = null,

    /// A program status record, whole, in rex's shape; every report
    /// replaces its record completely.
    pub const Status = struct {
        /// "" for the root record.
        id: []u8,
        state: State,
        kind: Kind = .none,
        /// 0 to 100; working and blocked records only.
        progress: ?u7 = null,
        app: []u8 = &.{},
        effective_app: []u8 = &.{},
        /// Plain text from the program: show it through status.plain.
        title: []u8 = &.{},
        msg: []u8 = &.{},
        /// updated_at, the server's wall clock, in ms since the epoch; 0 when unreadable.
        updated_ms: i64 = 0,
        /// The foreground process's name when the report arrived.
        owner: []u8 = &.{},

        fn deinit(self: Status, a: std.mem.Allocator) void {
            for ([_][]u8{ self.id, self.app, self.effective_app, self.title, self.msg, self.owner }) |s| a.free(s);
        }
    };
    pub const State = enum { idle, working, done, blocked, @"error" };
    /// What a blocked program waits for; an unknown kind reads as none.
    pub const Kind = enum { none, permission, question, auth };
    pub const Osc94 = struct { state: enum { set, indeterminate, pause, @"error" }, progress: ?u7 = null };
    /// A status event held, with its seq; the payload owned.
    pub const Held = struct { seq: u64, kind: StatusEvent, payload: []u8 };

    fn deinit(self: *Facts, a: std.mem.Allocator) void {
        for ([_][]u8{ self.title, self.title_owner, self.process, self.argv0, self.cwd, self.pwd, self.home, self.audio, self.ports }) |s| a.free(s);
        self.freeTunnel(a);
        self.clearStatus(a);
        self.status.deinit(a);
        self.unknown(a);
        self.held.deinit(a);
    }

    /// No answer of this connection yet: what waited for the last one's
    /// goes, its seqs being that connection's.
    fn unknown(self: *Facts, a: std.mem.Allocator) void {
        self.status_known = false;
        for (self.held.items) |e| a.free(e.payload);
        self.held.clearRetainingCapacity();
    }

    fn clearStatus(self: *Facts, a: std.mem.Allocator) void {
        for (self.status.items) |s| s.deinit(a);
        self.status.clearRetainingCapacity();
    }

    fn freeTunnel(self: *Facts, a: std.mem.Allocator) void {
        const t = self.tunnel orelse return;
        for ([_][]const u8{ t.flavor, t.target, t.address, t.client_address, t.client_target }) |s| a.free(s);
        self.tunnel = null;
    }

    fn setTunnel(self: *Facts, a: std.mem.Allocator, t: api.TunnelInfo) !void {
        var held: api.TunnelInfo = .{ .last_owner = t.last_owner };
        errdefer for ([_][]const u8{ held.flavor, held.target, held.address, held.client_address, held.client_target }) |s| a.free(s);
        inline for (.{ "flavor", "target", "address", "client_address", "client_target" }) |name| @field(held, name) = try a.dupe(u8, @field(t, name));
        self.freeTunnel(a);
        self.tunnel = held;
    }
};

/// A data.connect answer for a pane: the ticket, or null on failure, and
/// when the host thread received it.
pub const Ticket = struct { block: api.BlockId, ticket: ?[16]u8, rx_ns: u64 = 0 };

/// A call waiting for its answer. A counted call waits on rex alone:
/// client.action may wait on the person's reply to a prompt, and so may the
/// ordered methods sent behind it.
pub const Pending = struct {
    purpose: Purpose,
    sent_ns: u64,
    method: Method,
    counted: bool,
    runs_lua: bool = false,
};

pub const Method = struct {
    buf: [40]u8 = @splat(0),
    len: u8 = 0,

    pub fn of(name: []const u8) Method {
        var m: Method = .{ .len = @intCast(@min(name.len, 40)) };
        @memcpy(m.buf[0..m.len], name[0..m.len]);
        return m;
    }

    pub fn text(self: *const Method) []const u8 {
        return self.buf[0..self.len];
    }
};

/// The methods rex runs one at a time in arrival order (rex's API reference, "Order of Requests").
const ordered_methods = [_][]const u8{ "block.close", "block.event", "client.action", "client.key", "client.undo_close", "focus_history.reverse", "server.focus_history.reverse", "session.close_layer", "session.close_window", "session.detach_block", "session.disown_block", "session.float_block", "session.focus_block", "session.focus_direction", "session.focus_next_pane", "session.focus_next_window", "session.focus_previous_pane", "session.focus_previous_window", "session.focus_window", "session.move_block", "session.move_window", "session.new_layer", "session.new_split", "session.new_window", "session.own_block", "session.set_layer_state", "session.swap_blocks", "session.transfer_window", "session.zoom_block" };

pub const Clock = struct {
    ctx: ?*anyopaque = null,
    func: *const fn (?*anyopaque) u64 = monotonic,

    pub const asleep: Clock = .{ .func = boot };

    fn monotonic(_: ?*anyopaque) u64 {
        return os.monotonicNs();
    }

    fn boot(_: ?*anyopaque) u64 {
        return os.bootNs();
    }
};

fn msOf(ns: u64) u32 {
    return @truncate(ns / std.time.ns_per_ms);
}

pub const Conn = union(enum) {
    connecting,
    up,
    down: Down,
    /// The person disconnected it (Disconnect Host…): nothing dials it
    /// until Connect Host….
    paused,

    pub const Down = rex.In.Down;
};

/// A listed host nom can't dial: its row says why, and nothing retries it.
pub const Refused = struct { listed_id: []u8, label: []u8, why: endpoint.NoDial };

/// A pane on a host: what a paste, an upload or a download is for.
pub const Target = struct { host: HostHandle, session: api.SessionId, block: api.BlockId };

pub const About = struct { host: HostHandle, session: ?api.SessionId = null, window: ?api.WindowId = null, block: ?api.BlockId = null };

/// A client as client.list, client_joined and client_changed give it.
const ClientSeen = struct { client_id: api.ClientId, info: struct { label: []const u8 = "" } = .{} };

pub const Host = struct {
    store: *Store,
    name: []u8,
    listed_id: []u8,
    link: *rex.Host,
    conn: Conn = .connecting,
    /// Set on the first up; a host never up isn't listed.
    ever_up: bool = false,
    /// hosts.list's icon name for a listed host; empty for the own host.
    icon: []u8 = &.{},
    client_id: ?api.ClientId = null,
    host_id: []u8 = &.{},
    audio_flavors: ?std.EnumSet(rex_audio.Flavor) = null,
    creators: []u8 = &.{},
    /// The key every saved fact about the host is kept by: from its listed
    /// id at once, or for the own host from the host_id of its first up,
    /// else a run key; null until then.
    key: ?HostKey = null,
    handle: HostHandle,
    try_index: usize = 0,
    sessions: std.ArrayList(Session) = .empty,
    synced: bool = false,
    first_listed: bool = false,
    list_seq: u64 = 0,
    held_events: std.ArrayList([]u8) = .empty,
    views: std.AutoArrayHashMapUnmanaged(api.SessionId, ViewSlot) = .empty,
    listed: std.AutoHashMapUnmanaged(api.SessionId, *HeldListed) = .empty,
    plugins: ?*HeldPlugins = null,
    typed: ?struct { block: api.BlockId, at_ns: u64 } = null,
    exited: ?api.SessionId = null,
    facts: std.AutoHashMapUnmanaged(api.BlockId, Facts) = .empty,
    pending: std.AutoHashMapUnmanaged(u64, Pending) = .empty,
    /// The session shown on this host, its attach asked. rex keeps nom
    /// attached to every session it has shown, and holds that list itself.
    attached: ?api.SessionId = null,
    /// The attached session once rex has answered the attach: calls that
    /// need the attachment, as own_block does, wait for it.
    joined: ?api.SessionId = null,
    want_attach: ?api.SessionId = null,
    outcomes: std.ArrayList(Outcome) = .empty,
    /// Calls made for the person's acts, and keys, that failed, with rex's
    /// message, until the window shows them.
    failures: std.ArrayList(Failure) = .empty,
    tickets: std.ArrayList(Ticket) = .empty,
    login: ?Login = null,
    question: ?Question = null,
    /// The last bootstrap's data tickets, by block, each used once.
    ready: std.AutoHashMapUnmanaged(api.BlockId, Ready) = .empty,
    hosts_hash: []u8 = &.{},
    hosts_body: []u8 = &.{},
    hosts_gen: u32 = 0,
    /// Paused, and the host thread hasn't yet said it rests: what it still
    /// sends is of the connection the pause ended, so it is ignored.
    pausing: bool = false,
    keymap_text: []u8 = &.{},
    keymap_hash: []u8 = &.{},
    keymap_gen: u32 = 0,
    raised: std.ArrayList(Raised) = .empty,
    /// The clients on the server, each with the label it gave itself
    /// (info.label, "" for none), owned: client.list, kept by client_joined,
    /// client_changed and client_left, a lost one included until it leaves.
    clients: std.AutoHashMapUnmanaged(api.ClientId, []const u8) = .empty,
    /// False until client.list answers since the last up.
    clients_known: bool = false,
    /// Send to the host thread's receipt, and receipt to the store taking it.
    answer: stats.Timing = .{},
    lag: stats.Timing = .{},
    /// The host thread's receipt of the last event; 0 before any.
    last_event_rx_ns: u64 = 0,
    /// The oldest counted call outstanding, watched as a spell.
    pending_mark: watch.Entry = .{},
    actions_pending: u32 = 0,
    probe: Probe = .{},
    checking: RexCheck = .{},
    ring: Ring = .{},
    /// The server process this host last bootstrapped against, kept across a
    /// down until the next bootstrap.
    instance: Instance = .{},

    pub const Raised = struct { type: []u8, payload: []u8 };
    /// What bootstrap's server_status says of the server process, and what
    /// server.version said of it once asked: the Server page's facts.
    pub const Instance = struct {
        id: []u8 = &.{},
        /// The server's start, in ms since the epoch.
        started_ms: ?i64 = null,
        exit_empty: bool = false,
        /// server.version's answer as rex wrote it; empty until it comes.
        version: []u8 = &.{},
        /// The exit_empty warning was shown for this process.
        warned: bool = false,
    };
    pub const Failure = struct {
        of: union(enum) { act: failure.Act, key: KeyCall },
        message: []u8,
        code: control.ErrorCode,
        sent_ns: u64,
    };
    pub const Ready = struct { ticket: [16]u8, expires_ns: u64 };

    pub fn dialTry(self: *const Host) endpoint.Try {
        return self.link.line.tries[@min(self.try_index, self.link.line.tries.len - 1)];
    }

    pub fn troubleTry(self: *const Host) endpoint.Try {
        if (self.conn == .down) {
            const failed = self.link.line.tries[self.conn.down.try_index];
            if (failed == .ssh) return failed;
        }
        return self.dialTry();
    }

    pub fn isUp(self: *const Host) bool {
        return self.conn == .up;
    }

    pub fn isThisComputer(self: *const Host) bool {
        return self.listed_id.len == 0 and self.dialTry() == .unix;
    }

    pub fn disconnectable(self: *const Host) bool {
        return self.listed_id.len > 0 and self.conn != .paused;
    }

    /// A pane's stream dropped: a host that is up asks its link at once
    /// whether it lives too, rather than a keepalive period later.
    pub fn streamDropped(self: *Host) void {
        if (self.isUp()) self.link.pingNow();
    }

    /// Whether the sidebar lists the host: it has been up on this run or an
    /// earlier one (the store's `been_up`), or is the own server's.
    pub fn known(self: *const Host) bool {
        return self.listed_id.len == 0 or self.beenUp() or self.store.added.has(self.listed_id);
    }

    pub fn beenUp(self: *const Host) bool {
        return self.ever_up or self.store.been_up.has(self.listed_id);
    }

    pub fn waits(self: *const Host) bool {
        return self.question != null or self.login != null;
    }

    pub fn view(self: *const Host, id: api.SessionId) ?*const api.View {
        const slot = self.views.getPtr(id) orelse return null;
        return if (slot.held) |h| &h.view else null;
    }

    pub fn viewBehind(self: *const Host, id: api.SessionId) bool {
        const slot = self.views.getPtr(id) orelse return false;
        return slot.want > if (slot.held) |h| h.view.revision else 0;
    }

    pub fn session(self: *const Host, id: api.SessionId) ?*const Session {
        for (self.sessions.items) |*s| if (s.id.eql(id)) return s;
        return null;
    }

    pub fn sessionIndex(self: *const Host, id: api.SessionId) ?usize {
        for (self.sessions.items, 0..) |s, i| if (s.id.eql(id)) return i;
        return null;
    }

    pub fn listedBlocks(self: *const Host, session_id: api.SessionId) []const api.ListedBlock {
        const held = self.listed.get(session_id) orelse return &.{};
        return held.blocks;
    }

    /// The call out for a session's view or its blocks, if one is: one of
    /// each is out per session.
    pub fn asking(self: *Host, comptime of: std.meta.Tag(Purpose), s: api.SessionId) ?@TypeOf(self.pending).Entry {
        var it = self.pending.iterator();
        while (it.next()) |e| switch (e.value_ptr.purpose) {
            .view => |v| if (of == .view and v.eql(s)) return e,
            .list_blocks => |l| if (of == .list_blocks and l.session.eql(s)) return e,
            else => {},
        };
        return null;
    }

    pub fn awaits(self: *const Host, method: []const u8) bool {
        var it = self.pending.valueIterator();
        while (it.next()) |p| if (std.mem.eql(u8, p.method.text(), method)) return true;
        return false;
    }

    pub fn fetchListed(self: *Host, s: api.SessionId) void {
        if (self.asking(.list_blocks, s)) |e| {
            e.value_ptr.purpose.list_blocks.again = true;
        } else _ = self.callWith("session.list_blocks", .{ .session_id = s }, .{ .list_blocks = .{ .session = s } });
    }

    pub fn factsOf(self: *const Host, block: api.BlockId) ?*const Facts {
        return self.facts.getPtr(block);
    }

    /// Sends a request; its answer goes to purpose. Its request id, or null
    /// while down.
    pub fn call(self: *Host, method: []const u8, payload: []const u8, purpose: Purpose) ?u64 {
        const id = self.link.send(method, payload) orelse return null;
        const runs_lua = std.mem.eql(u8, method, "client.action") or (purpose == .key and purpose.key.lua);
        const behind = self.actions_pending > 0 and for (ordered_methods) |m| {
            if (std.mem.eql(u8, m, method)) break true;
        } else false;
        const copies_first = std.mem.endsWith(u8, method, ".drop");
        const counted = !runs_lua and !behind and !copies_first;
        if (runs_lua) self.actions_pending += 1;
        const now = self.store.now();
        self.ring.add(.{ .at_ns = now, .kind = .call, .name = .of(method), .bytes = @truncate(payload.len) });
        self.pending.put(self.store.alloc, id, .{ .purpose = purpose, .sent_ns = now, .method = .of(method), .counted = counted, .runs_lua = runs_lua }) catch return id;
        if (counted) self.settlePending(now);
        return id;
    }

    /// The person is told that a call made for their act, or a key, failed.
    fn tell(self: *Host, of: @FieldType(Failure, "of"), err: control.CallError, sent_ns: u64) void {
        const a = self.store.alloc;
        const why = a.dupe(u8, err.message) catch return;
        self.failures.append(a, .{ .of = of, .message = why, .code = err.code, .sent_ns = sent_ns }) catch return a.free(why);
        self.store.changed();
    }

    fn settlePending(self: *Host, now_ns: u64) void {
        var oldest: ?u64 = null;
        var it = self.pending.valueIterator();
        while (it.next()) |p| if (p.counted and (oldest == null or p.sent_ns < oldest.?)) {
            oldest = p.sent_ns;
        };
        const mark = &self.pending_mark.mark;
        if (oldest) |at| mark.begin(.pending, 0, msOf(at)) else mark.rest(.none, msOf(now_ns));
    }

    pub fn who(self: *const Host) log.Who {
        return .{ .host = self.name };
    }

    pub fn sendProbe(self: *Host) void {
        if (self.probe.sent_ns != 0 or !self.isUp()) return;
        const now = self.store.now();
        if (self.call("server.version", "{}", .probe) != null) self.probe.sent_ns = @max(now, 1);
    }

    /// Check Pane's calls to rex for one block. Answers to an earlier check
    /// are dropped by serial; a call not sent counts as answered.
    pub fn check(self: *Host, serial: u32, session_id: api.SessionId, block: api.BlockId) void {
        self.dropCheck();
        self.checking = .{ .serial = serial, .sent_ns = self.store.now() };
        const sent = [_]?u64{
            self.call("server.version", "{}", .{ .check = .{ .serial = serial, .part = .version } }),
            self.screenCall("modes", session_id, block, api.NoArgs{}, .{ .check = .{ .serial = serial, .part = .modes } }),
            self.screenCall("process", session_id, block, api.NoArgs{}, .{ .check = .{ .serial = serial, .part = .process } }),
            self.screenCall("format", session_id, block, .{ .format = "text", .trim = true }, .{ .check = .{ .serial = serial, .part = .format } }),
        };
        for (sent, std.enums.values(CheckPart)) |id, part| if (id == null) self.checking.done.insert(part);
    }

    /// Frees the format text the window has read.
    pub fn dropCheck(self: *Host) void {
        if (self.checking.text) |t| self.store.alloc.free(t);
        self.checking.text = null;
    }

    /// Ends the check the window has read: parts still to come are dropped.
    pub fn closeCheck(self: *Host) void {
        self.dropCheck();
        self.checking.serial = 0;
    }

    pub fn callWith(self: *Host, method: []const u8, value: anytype, purpose: Purpose) ?u64 {
        const text = api.payload(self.store.alloc, value) catch return null;
        defer self.store.alloc.free(text);
        return self.call(method, text, purpose);
    }

    pub fn blockCall(self: *Host, method: []const u8, session_id: api.SessionId, block: api.BlockId, args: anytype, purpose: Purpose) ?u64 {
        return self.callWith(method, .{ .session_id = session_id, .block_id = block, .args = args }, purpose);
    }

    pub fn openItems(self: *Host, session_id: api.SessionId, opener: api.BlockId, items: []const Item, purpose: Purpose) ?u64 {
        return self.callWith("session.open_items", .{ .session_id = session_id, .opener = opener, .items = items }, purpose);
    }

    pub fn heldBlock(self: *const Host, session_id: api.SessionId, block: api.BlockId) ?struct { creator_name: []const u8, kind: api.BlockKind, host_id: []const u8, drag: bool, drop: ?[]const []const u8, availability: ?api.Availability = null } {
        if (self.view(session_id)) |v| if (v.windowOf(block)) |w| if (w.block(block)) |b| return .{ .creator_name = b.creator_name, .kind = b.kind(), .host_id = b.host_id, .drag = b.drag, .drop = b.drop, .availability = b.availability };
        for (self.listedBlocks(session_id)) |b| if (b.block_id) |id| if (id.eql(block)) return .{ .creator_name = b.creator_name, .kind = b.kind(), .host_id = b.host_id, .drag = b.drag, .drop = b.drop };
        return null;
    }

    pub fn hasTerminalCreator(self: *const Host, session_id: api.SessionId, block: api.BlockId) bool {
        return std.mem.eql(u8, self.creatorOf(session_id, block), api.terminal_creator);
    }

    fn creatorOf(self: *const Host, session_id: api.SessionId, block: api.BlockId) []const u8 {
        return if (self.heldBlock(session_id, block)) |held| held.creator_name else api.terminal_creator;
    }

    pub fn screenMethod(self: *const Host, buf: *[128]u8, comptime method: []const u8, session_id: api.SessionId, block: api.BlockId) ?[]const u8 {
        return std.fmt.bufPrint(buf, "{s}." ++ method, .{self.creatorOf(session_id, block)}) catch null;
    }

    pub fn screenCall(self: *Host, comptime method: []const u8, session_id: api.SessionId, block: api.BlockId, args: anytype, purpose: Purpose) ?u64 {
        var buf: [128]u8 = undefined;
        return self.blockCall(self.screenMethod(&buf, method, session_id, block) orelse return null, session_id, block, args, purpose);
    }

    /// Refresh Sessions: reads the session list again, then every session's
    /// view and blocks.
    pub fn refresh(self: *Host) void {
        _ = self.call("session.list", "{}", .refresh);
    }

    pub fn sessionOf(self: *const Host, block: api.BlockId) ?api.SessionId {
        var it = self.views.iterator();
        while (it.next()) |e| if (e.value_ptr.held) |h| if (h.view.windowOf(block) != null) return e.key_ptr.*;
        var lit = self.listed.iterator();
        while (lit.next()) |e| for (e.value_ptr.*.blocks) |b| if (b.block_id) |id| if (id.eql(block)) return e.key_ptr.*;
        return null;
    }

    pub fn attach(self: *Host, id: api.SessionId) void {
        if (self.attached) |old| if (old.eql(id)) return;
        self.leave();
        self.want_attach = id;
        if (!self.synced) return;
        self.attached = id;
        log.line(self.who(), "path", "step=attach_asked session={f}", .{id});
        _ = self.callWith("session.attach", .{ .session_id = id }, .{ .attach = id });
    }

    /// Leaving asks rex nothing: nom stays attached and keeps its claims,
    /// as Rex.app does, so no block it owns passes to another client.
    pub fn leave(self: *Host) void {
        self.want_attach = null;
        self.joined = null;
        self.attached = null;
    }

    pub fn takeReady(self: *Host, block: api.BlockId) ?[16]u8 {
        const kv = self.ready.fetchRemove(block) orelse return null;
        return if (kv.value.expires_ns > self.store.now()) kv.value.ticket else null;
    }

    fn putClient(self: *Host, cl: ClientSeen) !void {
        const a = self.store.alloc;
        const label = try a.dupe(u8, cl.info.label);
        errdefer a.free(label);
        const slot = try self.clients.getOrPut(a, cl.client_id);
        if (slot.found_existing) a.free(slot.value_ptr.*);
        slot.value_ptr.* = label;
    }

    fn hearLogin(self: *Host, heard: ?ssh_tunnel.Login) !void {
        const a = self.store.alloc;
        const said = heard orelse return self.endLogin();
        const text = try plainLines(a, said.text, .kept);
        if (said.started) {
            self.endLogin();
            self.login = .{ .text = text, .since_ns = self.store.now() };
            self.forgetReason();
            return;
        }
        defer a.free(text);
        const held = if (self.login) |*held| held else return;
        const all = try std.mem.join(a, "\n", &.{ held.text, text });
        defer a.free(all);
        try replace(a, &held.text, Login.newest(all));
    }

    fn endLogin(self: *Host) void {
        if (self.login) |held| self.store.alloc.free(held.text);
        self.login = null;
    }

    fn hearQuestion(self: *Host, heard: ?rex.In.Question) !void {
        const a = self.store.alloc;
        self.endQuestion();
        const said = heard orelse return;
        const text = try plainLines(a, said.asked.text, .dropped);
        defer a.free(text);
        const kept = Login.newest(text);
        const address = self.link.line.tries[said.try_index].ssh;
        try self.store.added.add(a, self.listed_id);
        self.question = .{ .serial = said.serial, .address = address, .asks = hosts.asksOf(said.asked.confirms, text, kept.len == text.len), .why = said.asked.why, .asked_ns = self.store.asleepNow(), .text = try a.dupe(u8, kept) };
        self.forgetReason();
    }

    fn forgetReason(self: *Host) void {
        if (!self.ever_up and self.conn == .down) self.conn = .connecting;
    }

    fn endQuestion(self: *Host) void {
        if (self.question) |held| self.store.alloc.free(held.text);
        self.question = null;
    }

    fn dropClients(self: *Host) void {
        var it = self.clients.valueIterator();
        while (it.next()) |label| self.store.alloc.free(label.*);
        self.clients.clearRetainingCapacity();
    }

    fn deinit(self: *Host) void {
        const a = self.store.alloc;
        watch.registry.leave(&self.pending_mark);
        self.link.destroy();
        self.reset();
        self.sessions.deinit(a);
        self.held_events.deinit(a);
        self.views.deinit(a);
        self.listed.deinit(a);
        self.facts.deinit(a);
        self.pending.deinit(a);
        self.dropCheck();
        for (self.outcomes.items) |o| o.deinit(a);
        self.outcomes.deinit(a);
        for (self.failures.items) |f| a.free(f.message);
        self.failures.deinit(a);
        self.tickets.deinit(a);
        self.ready.deinit(a);
        self.raised.deinit(a);
        self.clients.deinit(a);
        a.free(self.name);
        a.free(self.listed_id);
        a.free(self.icon);
        a.free(self.host_id);
        a.free(self.hosts_hash);
        a.free(self.hosts_body);
        a.free(self.keymap_text);
        a.free(self.keymap_hash);
        a.free(self.instance.id);
        a.free(self.instance.version);
        a.free(self.creators);
        a.destroy(self);
    }

    fn reset(self: *Host) void {
        const a = self.store.alloc;
        self.drop();
        for (self.sessions.items) |s| a.free(s.label);
        self.sessions.clearRetainingCapacity();
        for (self.views.values()) |slot| if (slot.held) |h| freeHeld(a, h);
        self.views.clearRetainingCapacity();
        var lit = self.listed.valueIterator();
        while (lit.next()) |h| freeHeld(a, h.*);
        self.listed.clearRetainingCapacity();
        self.dropPlugins();
        var fit = self.facts.valueIterator();
        while (fit.next()) |f| f.deinit(a);
        self.facts.clearRetainingCapacity();
        self.client_id = null;
    }

    pub fn creatorTitle(self: *const Host, a: std.mem.Allocator, name: []const u8) []const u8 {
        const held = api.parse(api.BlockCreators, a, self.creators) catch return "";
        for (held.creators orelse &.{}) |cr| if (std.mem.eql(u8, cr.name, name)) return cr.title;
        return "";
    }

    pub fn pluginList(self: *const Host) []const api.Plugin {
        const held = self.plugins orelse return &.{};
        return held.status.plugins orelse &.{};
    }

    fn dropPlugins(self: *Host) void {
        if (self.plugins) |held| freeHeld(self.store.alloc, held);
        self.plugins = null;
    }

    fn drop(self: *Host) void {
        const a = self.store.alloc;
        self.endLogin();
        self.endQuestion();
        var pit = self.pending.iterator();
        while (pit.next()) |e| {
            var buf: [160]u8 = undefined;
            const said = std.fmt.bufPrint(&buf, "{s} got no answer because the connection was lost. The server may or may not have performed it.", .{e.value_ptr.method.text()}) catch unreachable;
            log.kept(self.who(), std.log.Level.warn.asText(), "msg={f}", .{log.q(said)});
            switch (e.value_ptr.purpose) {
                .relay => |r| a.free(r.call_id),
                .reply => |r| self.outcomes.append(a, .{ .owner = r.owner, .id = e.key_ptr.*, .result = .lost }) catch {},
                else => {},
            }
        }
        for (self.held_events.items) |e| a.free(e);
        self.held_events.clearRetainingCapacity();
        for (self.views.values()) |*slot| slot.want = 0;
        self.exited = null;
        var fit = self.facts.valueIterator();
        while (fit.next()) |f| {
            f.seeded = false;
            f.unknown(a);
            a.free(f.audio);
            f.audio = &.{};
            f.audio_seq = 0;
            a.free(f.ports);
            f.ports = &.{};
            f.ports_seq = 0;
        }
        self.pending.clearRetainingCapacity();
        self.actions_pending = 0;
        self.settlePending(self.store.now());
        self.probe.sent_ns = 0;
        self.checking.done = .full;
        self.tickets.clearRetainingCapacity();
        for (self.raised.items) |r| {
            a.free(r.type);
            a.free(r.payload);
        }
        self.raised.clearRetainingCapacity();
        self.ready.clearRetainingCapacity();
        self.dropClients();
        self.clients_known = false;
        self.synced = false;
        self.list_seq = 0;
        self.attached = null;
        self.joined = null;
    }
};

fn freeHeld(a: std.mem.Allocator, h: anytype) void {
    if (@TypeOf(h) == *HeldView) h.settle(a);
    h.arena.deinit();
    a.destroy(h);
}

/// A view's or a listing's own arena, held by a new H, holding what `body`
/// parses to as T, which the caller takes the view or the blocks from.
fn holdParsed(a: std.mem.Allocator, comptime H: type, comptime T: type, body: []const u8) !struct { held: *H, parsed: T } {
    const held = try a.create(H);
    held.* = .{ .arena = std.heap.ArenaAllocator.init(a) };
    errdefer freeHeld(a, held);
    return .{ .held = held, .parsed = try api.parse(T, held.arena.allocator(), body) };
}

/// Asked as a host whose key is known is added: the session its first
/// bootstrap attaches.
pub const WantFor = struct { ctx: *anyopaque, func: *const fn (*anyopaque, HostKey) ?api.SessionId };

/// A host's key: its listed id, or for the own host the host_id rex reports
/// in its up, or a run key when it reports none. Every fact nom keeps about a
/// host is kept by it, never by the name rex may change. Its text is held
/// once, in Store.keys.
pub const HostKey = enum(u32) { _ };

/// The store's id for a host object on this run: given when the host is
/// made, never given again. What keeps a host past a call keeps its handle
/// and finds the host through Store.host, which finds none once the store
/// has let it go, even where another host has taken its key.
pub const HostHandle = enum(u32) { _ };

/// The first field reachable from T that holds a Host, or null. A host the
/// store lets go is freed at the next Store.pump (gone), so what keeps one
/// past a call keeps its handle. The walk goes through pointers, optionals,
/// arrays, slices, error unions, structs, unions, maps (by their KV) and
/// MultiArrayLists (by their element); it stops at the Store, at opaque
/// types (*anyopaque among them), functions and C pointers.
pub fn holdsNoHost(comptime T: type) ?[]const u8 {
    @setEvalBranchQuota(10_000_000);
    return hostIn(T, "", &.{}).bad;
}

/// The walk so far: the structs and unions looked through, each once, and
/// the path to the first Host found.
const Walked = struct { seen: []const type, bad: ?[]const u8 = null };

fn hostIn(comptime T: type, comptime path: []const u8, comptime seen: []const type) Walked {
    if (T == Host) return .{ .seen = seen, .bad = path };
    if (T == Store) return .{ .seen = seen };
    switch (@typeInfo(T)) {
        .pointer => |p| if (p.size != .c) return hostIn(p.child, path, seen),
        .optional => |o| return hostIn(o.child, path, seen),
        .array => |a| return hostIn(a.child, path, seen),
        .error_union => |e| return hostIn(e.payload, path, seen),
        .@"struct", .@"union" => {
            for (seen) |held| if (held == T) return .{ .seen = seen };
            var at: Walked = .{ .seen = seen ++ .{T} };
            if (@typeInfo(T) == .@"struct") {
                if (@hasDecl(T, "KV")) at = hostIn(T.KV, path ++ "[]", at.seen);
                if (listOf(T)) |E| if (at.bad == null) {
                    at = hostIn(E, path ++ "[]", at.seen);
                };
            }
            const info = if (@typeInfo(T) == .@"struct") @typeInfo(T).@"struct" else @typeInfo(T).@"union";
            inline for (info.field_names, info.field_types) |name, ty| if (at.bad == null) {
                at = hostIn(ty, path ++ "." ++ name, at.seen);
            };
            return at;
        },
        else => {},
    }
    return .{ .seen = seen };
}

/// T's element when T is a MultiArrayList, whose items sit behind bytes.
fn listOf(comptime T: type) ?type {
    if (!@hasDecl(T, "Slice") or !@hasDecl(T, "get") or !@hasField(T, "bytes")) return null;
    const E = @typeInfo(@TypeOf(T.get)).@"fn".return_type.?;
    return if (T == std.MultiArrayList(E)) E else null;
}

/// Whether what is kept by a key may be written: a run key's never is.
const Keep = enum { kept, run };

/// Listed host ids prefs.json keeps: membership, the person's order, and
/// the generation that moves when they change.
pub const IdSet = struct {
    items: std.ArrayList([]u8) = .empty,
    gen: u32 = 0,

    pub fn deinit(self: *IdSet, a: std.mem.Allocator) void {
        for (self.items.items) |id| a.free(id);
        self.items.deinit(a);
    }

    pub fn has(self: *const IdSet, id: []const u8) bool {
        for (self.items.items) |held| if (std.mem.eql(u8, held, id)) return true;
        return false;
    }

    pub fn rank(self: *const IdSet, id: []const u8) usize {
        for (self.items.items, 0..) |held, i| if (std.mem.eql(u8, held, id)) return i;
        return self.items.items.len;
    }

    fn append(self: *IdSet, a: std.mem.Allocator, id: []const u8) !void {
        const held = try a.dupe(u8, id);
        errdefer a.free(held);
        try self.items.append(a, held);
    }

    pub fn add(self: *IdSet, a: std.mem.Allocator, id: []const u8) !void {
        if (self.has(id)) return;
        try self.append(a, id);
        self.gen +%= 1;
    }

    pub fn remove(self: *IdSet, a: std.mem.Allocator, id: []const u8) void {
        for (self.items.items, 0..) |held, i| if (std.mem.eql(u8, held, id)) {
            a.free(self.items.orderedRemove(i));
            self.gen +%= 1;
            return;
        };
    }

    /// The ids prefs.json held, before any host is listed: no generation.
    pub fn load(self: *IdSet, a: std.mem.Allocator, ids: []const []const u8) !void {
        for (ids) |id| if (!self.has(id)) try self.append(a, id);
    }

    pub fn retain(self: *IdSet, a: std.mem.Allocator, entries: []const api.ListedHost) void {
        var i: usize = 0;
        while (i < self.items.items.len) {
            if (for (entries) |e| {
                if (std.mem.eql(u8, e.id, self.items.items[i])) break true;
            } else false) {
                i += 1;
            } else {
                a.free(self.items.orderedRemove(i));
                self.gen +%= 1;
            }
        }
    }

    pub fn replace(self: *IdSet, a: std.mem.Allocator, ids: []const []const u8) !void {
        var next: std.ArrayList([]u8) = .empty;
        errdefer {
            for (next.items) |id| a.free(id);
            next.deinit(a);
        }
        for (ids) |id| {
            const held = try a.dupe(u8, id);
            errdefer a.free(held);
            try next.append(a, held);
        }
        self.deinit(a);
        self.items = next;
        self.gen +%= 1;
    }

    pub fn toSlice(self: *const IdSet, a: std.mem.Allocator) ![]const []const u8 {
        const out = try a.alloc([]const u8, self.items.items.len);
        for (self.items.items, out) |held, *slot| slot.* = held;
        return out;
    }
};

pub const Store = struct {
    alloc: std.mem.Allocator,
    hosts: std.ArrayList(*Host) = .empty,
    gone: std.ArrayList(*Host) = .empty,
    /// The hosts whose link came up since the last pump.
    ups: std.ArrayList(*Host) = .empty,
    waits_changed: std.ArrayList(*Host) = .empty,
    /// Each block whose program status summary an event moved since the last
    /// pump, in the order applied; status.Attention takes them.
    moves: std.ArrayList(Move) = .empty,
    hosts_answers: std.ArrayList(HostKey) = .empty,
    /// The own host's list's entries nom can't dial, in its order.
    refused: std.ArrayList(Refused) = .empty,
    /// Something drawn from the store changed since the window last drew.
    dirty: bool = false,
    wake: rex.Wake,
    clock: Clock = .{},
    asleep_clock: Clock = .asleep,
    /// The client label each hello carries, as rex keeps it.
    label: []u8 = &.{},
    recorded: []const shortcuts.Entry = &.{},
    want_for: ?WantFor = null,
    /// The listed ids of the hosts the person disconnected, kept in
    /// prefs.json: loaded before the hosts are listed, and a host is created
    /// paused when its id is here.
    disconnected: IdSet = .{},
    /// The listed ids of the hosts that have been up, on this run or an
    /// earlier one, kept in prefs.json: the sidebar lists such a host even
    /// while it is down. It leaves when rex stops listing the id.
    been_up: IdSet = .{},
    added: IdSet = .{},
    waits_ms: []const i64 = &rex.backoff_ms,
    /// The order the person gave the listed hosts (Settings › Remote Hosts),
    /// kept in prefs.json by listed id: the sidebar's order, after the own
    /// host. rex sorts hosts.list by label, so the order is this device's.
    /// `hosts` is kept in it; a host it doesn't name follows, by label.
    host_order: IdSet = .{},
    /// The text of every host key met on this run, from rex or prefs.json,
    /// held once: a HostKey is its index.
    keys: std.StringArrayHashMapUnmanaged(Keep) = .empty,
    /// The keys of the listed ids rex's lists stopped naming since the last
    /// pump: what nom keeps by them goes.
    unlisted: std.ArrayList(HostKey) = .empty,
    last_owner: u32 = 0,
    open_owners: u32 = 0,
    last_handle: u32 = 0,

    pub fn init(a: std.mem.Allocator, wake: rex.Wake) Store {
        return .{ .alloc = a, .wake = wake };
    }

    pub fn hostIdsGen(self: *const Store) u32 {
        return self.disconnected.gen +% self.been_up.gen +% self.host_order.gen;
    }

    /// The three lists as prefs.json held them, before any host is listed.
    pub fn loadHostIds(self: *Store, disconnected: []const []const u8, been_up: []const []const u8, host_order: []const []const u8) void {
        self.disconnected.load(self.alloc, disconnected) catch |err| std.log.warn("preferences' disconnected hosts not loaded: {s}", .{@errorName(err)});
        self.been_up.load(self.alloc, been_up) catch |err| std.log.warn("preferences' known hosts not loaded: {s}", .{@errorName(err)});
        self.host_order.load(self.alloc, host_order) catch |err| std.log.warn("preferences' host order not loaded: {s}", .{@errorName(err)});
    }

    pub fn now(self: *const Store) u64 {
        return self.clock.func(self.clock.ctx);
    }

    pub fn asleepNow(self: *const Store) u64 {
        return self.asleep_clock.func(self.asleep_clock.ctx);
    }

    pub fn deinit(self: *Store) void {
        for (self.hosts.items) |h| h.deinit();
        self.hosts.deinit(self.alloc);
        for (self.gone.items) |h| h.deinit();
        self.gone.deinit(self.alloc);
        self.ups.deinit(self.alloc);
        self.waits_changed.deinit(self.alloc);
        self.moves.deinit(self.alloc);
        self.hosts_answers.deinit(self.alloc);
        self.clearRefused();
        self.refused.deinit(self.alloc);
        self.alloc.free(self.label);
        for (self.keys.keys()) |text| self.alloc.free(text);
        self.keys.deinit(self.alloc);
        self.unlisted.deinit(self.alloc);
        self.disconnected.deinit(self.alloc);
        self.been_up.deinit(self.alloc);
        self.added.deinit(self.alloc);
        self.host_order.deinit(self.alloc);
    }

    fn hostBefore(self: *const Store, a: *Host, b: *Host) bool {
        if (a.listed_id.len == 0 or b.listed_id.len == 0) return a.listed_id.len == 0 and b.listed_id.len != 0;
        const ra = self.host_order.rank(a.listed_id);
        const rb = self.host_order.rank(b.listed_id);
        if (ra != rb) return ra < rb;
        return labelBefore(a.name, b.name);
    }

    fn sortHosts(self: *Store) void {
        std.mem.sort(*Host, self.hosts.items, @as(*const Store, self), hostBefore);
        self.changed();
    }

    /// The person's order, whole: every id Settings › Remote Hosts lists, as
    /// they now stand.
    pub fn setHostOrder(self: *Store, ids: []const []const u8) !void {
        try self.host_order.replace(self.alloc, ids);
        self.sortHosts();
    }

    fn noteUp(self: *Store, h: *Host) void {
        if (h.listed_id.len == 0) return;
        self.been_up.add(self.alloc, h.listed_id) catch {};
    }

    pub fn disconnect(self: *Store, h: *Host) !void {
        if (!h.disconnectable()) return;
        try self.disconnected.add(self.alloc, h.listed_id);
        self.endRelays(h);
        h.reset();
        h.link.up_gen = null;
        h.conn = .paused;
        h.pausing = true;
        h.link.pause();
        self.changed();
    }

    /// Connect Host…: dials again, and its sessions come back with its
    /// bootstrap. A link still ending its last connection is resumed when it
    /// says it rests.
    pub fn connect(self: *Store, h: *Host) void {
        if (h.conn != .paused) return;
        self.disconnected.remove(self.alloc, h.listed_id);
        h.conn = .connecting;
        if (!h.pausing) h.link.resumeLink();
        self.changed();
    }

    pub fn changed(self: *Store) void {
        self.dirty = true;
        self.wake.func(self.wake.ctx);
    }

    pub fn retry(self: *Store, h: *Host) void {
        self.dialAgain(h, .by_person);
    }

    fn dialAgain(self: *Store, h: *Host, asked: rex.Asked) void {
        switch (h.conn) {
            .down => |*d| d.failed = false,
            .connecting => {},
            .up, .paused => return,
        }
        if (asked == .by_person) h.forgetReason();
        h.link.retryNow(asked);
        self.changed();
    }

    pub fn askAgain(self: *Store, h: *Host) void {
        h.endQuestion();
        self.waits_changed.append(self.alloc, h) catch {};
        self.retry(h);
    }

    pub fn answer(self: *Store, h: *Host, serial: u32, text: ?[]const u8) void {
        h.link.answer(serial, text, if (h.question) |*held| hosts.stale(held, self.asleepNow()) else false);
        const held = h.question orelse return;
        if (held.serial != serial) return;
        h.endQuestion();
        if (h.conn == .down) h.conn.down.failed = false;
        self.waits_changed.append(self.alloc, h) catch {};
        self.changed();
    }

    pub fn woke(self: *Store) void {
        for (self.hosts.items) |h| if (!h.waits()) switch (h.conn) {
            .up => h.link.pingNow(),
            .connecting => self.dialAgain(h, .by_wake),
            .down => |d| if (!d.needs_retry) self.dialAgain(h, .by_wake),
            .paused => {},
        };
    }

    pub fn setRecorded(self: *Store, entries: []const shortcuts.Entry) void {
        self.recorded = entries;
        for (self.hosts.items) |h| if (h.isUp()) self.fetchKeymap(h);
    }

    pub fn keepTicketsOf(self: *Store, shown: ?HostHandle) void {
        for (self.hosts.items) |h| if (h.handle != shown) {
            for (h.tickets.items) |t| log.line(h.who(), "ticket-dropped", "block={f} why=not-shown-host", .{t.block});
            h.tickets.clearRetainingCapacity();
        };
    }

    /// The client label: the next hello on every host carries it, and each
    /// host that is up is told now (client.set_label).
    pub fn setLabel(self: *Store, label: []const u8) void {
        const fit = control.fitLabel(label);
        if (std.mem.eql(u8, fit, self.label)) return;
        replace(self.alloc, &self.label, fit) catch return;
        for (self.hosts.items) |h| {
            h.link.setLabel(self.label);
            if (h.isUp()) _ = h.callWith("client.set_label", .{ .label = self.label }, .{ .act = .rename });
        }
    }

    pub fn addHost(self: *Store, name: []const u8, listed_id: []const u8, tries: []const endpoint.Try, expect: rex.Expect) !*Host {
        const h = try self.alloc.create(Host);
        errdefer self.alloc.destroy(h);
        h.* = .{
            .store = self,
            .name = try self.alloc.dupe(u8, name),
            .listed_id = try self.alloc.dupe(u8, listed_id),
            .link = undefined,
            .key = try self.keyOf(listed_id),
            .handle = self.newHandle(),
        };
        try self.hosts.append(self.alloc, h);
        h.want_attach = if (self.want_for) |w| if (h.key) |k| w.func(w.ctx, k) else null else null;
        const paused = listed_id.len > 0 and self.disconnected.has(listed_id);
        h.link = rex.Host.create(self.alloc, tries, expect, self.wake, .{ .label = self.label, .want = h.want_attach, .paused = paused, .watch = &h.pending_mark, .waits_ms = self.waits_ms }) catch |err| {
            _ = self.hosts.pop();
            return err;
        };
        h.pending_mark.nameHost(h.name);
        watch.registry.join(&h.pending_mark);
        if (paused) {
            h.conn = .paused;
            h.pausing = true;
        }
        self.changed();
        return h;
    }

    /// The key whose text is a listed id or a host_id, held from now on;
    /// none for empty text, which names no host, nor for a run key's.
    pub fn keyOf(self: *Store, text: []const u8) error{OutOfMemory}!?HostKey {
        if (text.len == 0) return null;
        const gop = try self.keys.getOrPut(self.alloc, text);
        if (gop.found_existing) return if (gop.value_ptr.* == .run) null else @fromBackingInt(@intCast(gop.index));
        gop.key_ptr.* = self.alloc.dupe(u8, text) catch |err| {
            _ = self.keys.pop();
            return err;
        };
        gop.value_ptr.* = .kept;
        return @fromBackingInt(@intCast(gop.index));
    }

    pub fn runKey(self: *Store, held: ?HostKey) error{OutOfMemory}!HostKey {
        if (held) |k| if (self.keys.values()[@backingInt(k)] == .run) return k;
        var buf: [32]u8 = undefined;
        var n = self.keys.count();
        while (self.keys.contains(std.fmt.bufPrint(&buf, "run:{d}", .{n}) catch unreachable)) n += 1;
        const text = try std.fmt.allocPrint(self.alloc, "run:{d}", .{n});
        errdefer self.alloc.free(text);
        try self.keys.putNoClobber(self.alloc, text, .run);
        return @fromBackingInt(@intCast(self.keys.count() - 1));
    }

    pub fn keptText(self: *const Store, key: HostKey) ?[]const u8 {
        return if (self.keys.values()[@backingInt(key)] == .run) null else self.keyText(key);
    }

    pub fn keeps(self: *const Store, text: []const u8) bool {
        const i = self.keys.getIndex(text) orelse return true;
        return self.keys.values()[i] == .kept;
    }

    pub fn knownKey(self: *const Store, text: []const u8) ?HostKey {
        return @fromBackingInt(@intCast(self.keys.getIndex(text) orelse return null));
    }

    pub fn keyText(self: *const Store, key: HostKey) []const u8 {
        return self.keys.keys()[@backingInt(key)];
    }

    pub fn hostByKey(self: *const Store, key: HostKey) ?*Host {
        for (self.hosts.items) |h| if (h.key == key) return h;
        return null;
    }

    pub fn host(self: *const Store, handle: HostHandle) ?*Host {
        for (self.hosts.items) |h| if (h.handle == handle) return h;
        return null;
    }

    pub fn stands(self: *const Store, about: About) bool {
        const h = self.host(about.host) orelse return false;
        const s = about.session orelse return true;
        if (h.conn == .paused) return false;
        if (!h.isUp() or !h.synced) return true;
        if (h.session(s) == null) return false;
        const v = h.view(s) orelse return true;
        if (about.window) |w| if (v.window(w) == null) return false;
        if (about.block) |b| return if (h.sessionOf(b)) |in| in.eql(s) else false;
        return true;
    }

    pub fn ownHost(self: *const Store) ?*Host {
        for (self.hosts.items) |h| if (h.listed_id.len == 0) return h;
        return null;
    }

    pub fn newHandle(self: *Store) HostHandle {
        self.last_handle +%= 1;
        return @fromBackingInt(self.last_handle);
    }

    /// Whether another host in the list has h's key, as one listed again
    /// with new endpoints does: what is kept by the key stays.
    pub fn heldElsewhere(self: *const Store, h: *const Host) bool {
        const key = h.key orelse return false;
        for (self.hosts.items) |o| if (o != h and o.key == key) return true;
        return false;
    }

    pub fn open(self: *Store) Owner {
        self.last_owner +%= 1;
        self.open_owners += 1;
        return @fromBackingInt(@intCast(self.last_owner));
    }

    /// rex has no cancel and may run the call anyway; one made for the
    /// person's act stays, and still tells them of its failure.
    pub fn close(self: *Store, owner: Owner) void {
        self.open_owners -= 1;
        for (self.hosts.items) |h| {
            var left = false;
            var it = h.pending.iterator();
            while (it.next()) |e| switch (e.value_ptr.purpose) {
                .reply => |r| if (r.owner == owner) {
                    if (r.act) |act| e.value_ptr.purpose = .{ .act = act } else {
                        if (e.value_ptr.runs_lua) h.actions_pending -|= 1;
                        h.pending.removeByPtr(e.key_ptr);
                        left = true;
                    }
                },
                else => {},
            };
            if (left) h.settlePending(self.now());
            var i: usize = 0;
            while (i < h.outcomes.items.len) {
                if (h.outcomes.items[i].owner == owner) h.outcomes.orderedRemove(i).deinit(self.alloc) else i += 1;
            }
        }
    }

    /// Takes a host out of the list: it sends nothing more, and its
    /// connection's calls end as a down ends them. It is freed at the next
    /// pump, after the window has read its outcomes and dropped what pointed
    /// at it (gone).
    pub fn removeHost(self: *Store, h: *Host) !void {
        for (self.hosts.items, 0..) |held, i| if (held == h) {
            try self.gone.ensureUnusedCapacity(self.alloc, 1);
            self.endRelays(h);
            h.link.up_gen = null;
            h.drop();
            _ = self.hosts.orderedRemove(i);
            self.gone.appendAssumeCapacity(h);
            self.changed();
            return;
        };
    }

    fn clearRefused(self: *Store) void {
        for (self.refused.items) |r| {
            self.alloc.free(r.listed_id);
            self.alloc.free(r.label);
        }
        self.refused.clearRetainingCapacity();
    }

    fn listHosts(self: *Store, own: *Host, body: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const list = try api.parse(api.HostsList, arena.allocator(), body);
        const entries = list.hosts orelse &.{};
        // The server that lists them is dialled over a socket here: so are
        // its listed sockets.
        const local = own.isThisComputer();
        for ([_]*const IdSet{ &self.disconnected, &self.been_up, &self.host_order }) |set| for (set.items.items) |id| try self.unlist(entries, id);
        for (self.hosts.items) |h| if (h.listed_id.len > 0) try self.unlist(entries, h.listed_id);
        self.disconnected.retain(self.alloc, entries);
        self.been_up.retain(self.alloc, entries);
        self.host_order.retain(self.alloc, entries);
        var stale: std.ArrayList(*Host) = .empty;
        defer stale.deinit(self.alloc);
        for (self.hosts.items) |h| {
            if (h.listed_id.len == 0) continue;
            const entry = for (entries) |e| {
                if (std.mem.eql(u8, e.id, h.listed_id)) break e;
            } else null;
            const keep = if (entry) |e| sameTries(h.link.line.tries, endpoint.listedDial(e.endpoints orelse &.{}, local)) else false;
            if (!keep) {
                if (entry == null) self.added.remove(self.alloc, h.listed_id);
                try stale.append(self.alloc, h);
                continue;
            }
            const e = entry.?;
            if (!std.mem.eql(u8, e.label, h.name)) {
                try replace(self.alloc, &h.name, e.label);
                watch.registry.rename(&h.pending_mark, h.name);
                self.changed();
            }
            try replace(self.alloc, &h.icon, e.icon);
        }
        for (stale.items) |h| try self.removeHost(h);
        self.clearRefused();
        for (entries) |e| {
            if (e.host_id.len > 0 and std.mem.eql(u8, e.host_id, own.host_id)) continue;
            if (for (self.hosts.items) |h| {
                if (std.mem.eql(u8, h.listed_id, e.id)) break true;
            } else false) continue;
            switch (endpoint.listedDial(e.endpoints orelse &.{}, local)) {
                .tries => |t| {
                    const added = try self.addHost(e.label, e.id, t.buf[0..t.len], .{ .host_id = e.host_id, .not_host_id = own.host_id });
                    try replace(self.alloc, &added.icon, e.icon);
                },
                .none => |why| {
                    const label = try self.alloc.dupe(u8, e.label);
                    errdefer self.alloc.free(label);
                    const id = try self.alloc.dupe(u8, e.id);
                    errdefer self.alloc.free(id);
                    try self.refused.append(self.alloc, .{ .listed_id = id, .label = label, .why = why });
                },
            }
        }
        self.sortHosts();
    }

    fn unlist(self: *Store, entries: []const api.ListedHost, id: []const u8) !void {
        for (entries) |e| if (std.mem.eql(u8, e.id, id)) return;
        const key = self.knownKey(id) orelse return;
        if (std.mem.indexOfScalar(HostKey, self.unlisted.items, key) == null) try self.unlisted.append(self.alloc, key);
    }

    pub fn pump(self: *Store) void {
        for (self.gone.items) |h| h.deinit();
        self.gone.clearRetainingCapacity();
        self.ups.clearRetainingCapacity();
        self.waits_changed.clearRetainingCapacity();
        self.moves.clearRetainingCapacity();
        self.unlisted.clearRetainingCapacity();
        var items: std.ArrayList(rex.In) = .empty;
        defer items.deinit(self.alloc);
        for (self.hosts.items) |h| {
            items.clearRetainingCapacity();
            h.link.take(&items) catch continue;
            for (items.items) |in| {
                defer in.deinit(self.alloc);
                self.apply(h, in);
            }
        }
        for (self.hosts_answers.items) |key| {
            const own = self.hostByKey(key) orelse continue;
            self.listHosts(own, own.hosts_body) catch |err| std.log.warn("{s}: dropped a message: {s}", .{ own.name, @errorName(err) });
        }
        self.hosts_answers.clearRetainingCapacity();
    }

    pub fn apply(self: *Store, h: *Host, in: rex.In) void {
        if (h.pausing) {
            if (in == .paused) {
                h.pausing = false;
                // Connect Host… was pressed meanwhile.
                if (h.conn != .paused) h.link.resumeLink();
            }
            return;
        }
        switch (in) {
            .paused => {},
            .up => |up| {
                h.link.up_gen = up.gen;
                h.link.resumed = up.resumed;
                h.link.api_revision = up.api_revision;
                h.conn = .up;
                h.ever_up = true;
                self.noteUp(h);
                self.ups.append(self.alloc, h) catch {};
                h.client_id = api.ClientId.parse(up.client_id) catch null;
                self.alloc.free(h.host_id);
                h.host_id = self.alloc.dupe(u8, up.host_id) catch &.{};
                if (h.listed_id.len == 0) h.key = if (h.host_id.len > 0) self.keyOf(h.host_id) catch null else self.runKey(h.key) catch null;
                h.try_index = up.try_index;
                h.ring.add(.{ .at_ns = self.now(), .kind = .up });
                log.line(h.who(), "connect", "try={d} resumed={}", .{ up.try_index, up.resumed });
                self.changed();
                self.booted(h, up) catch |err| log.line(h.who(), "bootstrap-unread", "err={t}", .{err});
            },
            .down => |down| {
                h.link.up_gen = null;
                log.line(h.who(), "close", "reason={t} failed={}", .{ down.reason, down.failed });
                self.endRelays(h);
                h.drop();
                // The next bootstrap attaches the session shown when the link went.
                h.link.want(h.want_attach);
                h.ring.add(.{ .at_ns = self.now(), .kind = .down, .name = .of(@tagName(down.reason)) });
                const forgotten = h.conn == .connecting;
                h.conn = .{ .down = down };
                if (down.retried < h.link.line.retries.load(.acquire)) {
                    h.conn.down.failed = false;
                    if (forgotten) h.forgetReason();
                }
                self.changed();
            },
            .login => |heard| {
                h.hearLogin(heard) catch |err| std.log.warn("{s}: a login's text not kept: {t}", .{ h.name, err });
                self.waits_changed.append(self.alloc, h) catch {};
                self.changed();
            },
            .question => |heard| {
                h.hearQuestion(heard) catch |err| std.log.warn("{s}: ssh's question not kept: {t}", .{ h.name, err });
                self.waits_changed.append(self.alloc, h) catch {};
                self.changed();
            },
            .message => |m| self.message(h, m.text, m.rx_ns) catch |err| std.log.warn("{s}: dropped a message: {s}", .{ h.name, @errorName(err) }),
        }
        if (!h.first_listed) h.first_listed = h.synced and !h.awaits("session.view") and !h.awaits("session.list_blocks") and !h.awaits("hosts.list");
    }

    /// One message from rex, applied as the pump applies each; rx_ns is the
    /// host thread's receipt, 0 for a held event replayed.
    pub fn message(self: *Store, h: *Host, text: []const u8, rx_ns: u64) anyerror!void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        switch (try control.decode(a, text)) {
            .welcome => {},
            .response => |r| {
                const id = std.fmt.parseInt(u64, r.id, 10) catch return;
                const p = (h.pending.fetchRemove(id) orelse return).value;
                self.settled(h, p, rx_ns);
                h.ring.add(.{ .at_ns = rx_ns, .kind = if (r.body == .ok) .answer else .failed, .name = p.method, .ms = msOf(rx_ns -| p.sent_ns), .bytes = @truncate(text.len) });
                switch (r.body) {
                    .ok => |body| try self.answered(h, id, p.purpose, body, a, rx_ns, r.seq),
                    .err => |err| self.failed(h, id, p, err, rx_ns),
                }
            },
            .event => |e| {
                if (rx_ns != 0) {
                    h.last_event_rx_ns = rx_ns;
                    h.ring.add(.{ .at_ns = rx_ns, .kind = .event, .name = .of(e.type), .bytes = @truncate(text.len) });
                }
                if (!h.synced) {
                    try h.held_events.append(self.alloc, try self.alloc.dupe(u8, text));
                    return;
                }
                if (e.seq <= h.list_seq) return;
                try self.event(h, e.type, e.payload, e.seq, a);
            },
        }
    }

    /// An answered call's timings; a counted call over 1 s is logged.
    fn settled(self: *Store, h: *Host, p: Pending, rx_ns: u64) void {
        const applied = self.now();
        h.answer.since(p.sent_ns, rx_ns);
        h.lag.since(rx_ns, applied);
        const took = rx_ns -| p.sent_ns;
        if (p.counted and took > std.time.ns_per_s) log.line(h.who(), "call-slow", "method={s} ms={d}", .{ p.method.text(), took / std.time.ns_per_ms });
        if (p.runs_lua) h.actions_pending -|= 1;
        if (p.counted) h.settlePending(applied);
    }

    fn failed(self: *Store, h: *Host, request_id: u64, p: Pending, err: control.CallError, rx_ns: u64) void {
        log.line(h.who(), "call-failed", "method={s} code={t} status={d} ms={d}", .{ p.method.text(), err.code, err.status, (rx_ns -| p.sent_ns) / std.time.ns_per_ms });
        switch (p.purpose) {
            .list_blocks => |l| if (l.again) h.fetchListed(l.session),
            .attach => |s| if (h.attached != null and h.attached.?.eql(s)) {
                h.attached = null;
            },
            .reply => |r| if (self.alloc.dupe(u8, err.message)) |why| {
                h.outcomes.append(self.alloc, .{ .owner = r.owner, .id = request_id, .result = .{ .failed = why } }) catch self.alloc.free(why);
            } else |_| {},
            .relay => |r| return self.relayed(r, .{ .failed = .{ err.code_text, err.message } }),
            .key => |k| return if (err.code == .internal or err.code == .timeout) h.tell(.{ .key = k }, err, p.sent_ns),
            .ticket => |b| {
                log.line(h.who(), "path", "block={f} step=connect_failed code={t}", .{ b, err.code });
                h.tickets.append(self.alloc, .{ .block = b, .ticket = null, .rx_ns = rx_ns }) catch {};
                self.changed();
            },
            .fact => |fact| {
                if (fact.kind == .program_status) if (h.facts.getPtr(fact.block)) |f| self.release(h, fact.block, f, 0) catch {};
            },
            .probe => return h.probe.answered(rx_ns),
            .check => |k| {
                if (k.serial != h.checking.serial) return;
                h.checking.done.insert(k.part);
                if (k.part == .format and err.code == .too_large) h.checking.too_large = true;
            },
            else => {},
        }
        const act = switch (p.purpose) {
            .act => |act| act,
            .reply => |r| r.act orelse return,
            else => return,
        };
        h.tell(.{ .act = act }, err, p.sent_ns);
    }

    /// session.bootstrap's answer, the connection's first, replaces what a
    /// down kept: the sessions, the attached session's view, its data
    /// tickets; then events whose seq is higher apply.
    fn booted(self: *Store, h: *Host, up: rex.Up) !void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const boot = try api.parse(api.Bootstrap, a, up.bootstrap);
        try self.holdInstance(h, boot.server_status);
        try self.reconcile(h, boot.attach_all.sessions orelse &.{});
        const attached = if (boot.attached_sessions) |list| if (list.len > 0) list[0].session.session_id else null else null;
        h.list_seq = up.seq;
        h.synced = true;
        if (attached) |s| {
            h.attached = s;
            h.joined = s;
            log.line(h.who(), "path", "step=attach_answered session={f} from=bootstrap", .{s});
            const got = try holdParsed(self.alloc, HeldView, api.Attached, up.bootstrap);
            got.held.view = got.parsed.attached_sessions.?[0].view;
            self.putView(h, s, got.held);
        }
        const expires = self.now();
        for (boot.data_tickets orelse &.{}) |t| {
            const ticket = data.decodeTicket(t.ticket) catch continue;
            try h.ready.put(self.alloc, t.block_id, .{ .ticket = ticket, .expires_ns = expires + t.expires_in_ms * std.time.ns_per_ms });
        }
        // Asked once events flow, so client_joined and client_left come
        // after the snapshot they change.
        _ = h.call("client.list", "{}", .client_list);
        _ = h.call("block_creator.list", "{}", .creators);
        const got_plugins = try holdParsed(self.alloc, HeldPlugins, struct { server_status: api.ServerStatus = .{} }, up.bootstrap);
        got_plugins.held.status = got_plugins.parsed.server_status;
        h.dropPlugins();
        self.putPlugins(h, got_plugins.held);
        for (h.sessions.items) |s| {
            if (attached == null or !s.id.eql(attached.?)) self.fetchView(h, s.id);
            h.fetchListed(s.id);
        }
        self.fetchKeymap(h);
        if (h.listed_id.len == 0) _ = h.call("hosts.list", "{}", .hosts_list);
        const held = try h.held_events.toOwnedSlice(self.alloc);
        defer {
            for (held) |e| self.alloc.free(e);
            self.alloc.free(held);
        }
        for (held) |text| self.message(h, text, 0) catch {};
    }

    /// The server's status replaces what the host held; a new process
    /// (rex's instance_id) has its version asked again and its warning due.
    fn holdInstance(self: *Store, h: *Host, st: api.ServerStatus) !void {
        const held = &h.instance;
        if (!std.mem.eql(u8, held.id, st.instance_id)) {
            try replace(self.alloc, &held.id, st.instance_id);
            try replace(self.alloc, &held.version, "");
            held.warned = false;
            if (st.instance_id.len > 0) _ = h.call("server.version", "{}", .server_version);
        }
        held.started_ms = api.parseTime(st.started_at);
        held.exit_empty = st.exit_empty;
    }

    /// rex's list of sessions replaces the host's, in its order; a session
    /// no longer listed goes with its view, listed blocks and their facts.
    fn reconcile(self: *Store, h: *Host, entries: []const api.SessionEntry) !void {
        var next: std.ArrayList(Session) = try .initCapacity(self.alloc, entries.len);
        errdefer {
            for (next.items) |s| self.alloc.free(s.label);
            next.deinit(self.alloc);
        }
        for (entries) |e| if (for (next.items) |s| {
            if (s.id.eql(e.session_id)) break false;
        } else true) next.appendAssumeCapacity(.{ .id = e.session_id, .label = try self.alloc.dupe(u8, e.label) });
        for (h.sessions.items) |old| {
            self.alloc.free(old.label);
            if (for (next.items) |s| {
                if (s.id.eql(old.id)) break false;
            } else true) self.forgetSession(h, old.id);
        }
        h.sessions.deinit(self.alloc);
        h.sessions = next;
        self.changed();
    }

    fn forgetSession(self: *Store, h: *Host, s: api.SessionId) void {
        const seen = h.views.fetchSwapRemove(s);
        const listed = h.listed.fetchRemove(s);
        if (seen) |kv| if (kv.value.held) |held| {
            self.forgetPanes(h, held);
            freeHeld(self.alloc, held);
        };
        if (listed) |kv| self.dropListed(h, kv.value);
        if (h.attached) |at| if (at.eql(s)) {
            h.attached = null;
            h.joined = null;
        };
        self.changed();
    }

    pub fn typedIn(self: *Store, h: *Host, block: api.BlockId) void {
        h.typed = .{ .block = block, .at_ns = self.now() };
    }

    fn forgetGone(self: *Store, h: *Host, block: api.BlockId) void {
        if (h.sessionOf(block) == null) self.forgetFacts(h, block);
    }

    fn forgetPanes(self: *Store, h: *Host, held: *HeldView) void {
        for (held.view.windowList()) |w| for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| self.forgetGone(h, id);
    }

    fn dropListed(self: *Store, h: *Host, held: *HeldListed) void {
        for (held.blocks) |b| if (b.block_id) |id| self.forgetGone(h, id);
        freeHeld(self.alloc, held);
    }

    fn forgetFacts(self: *Store, h: *Host, block: api.BlockId) void {
        var kv = h.facts.fetchRemove(block) orelse return;
        kv.value.deinit(self.alloc);
    }

    /// An event rex dropped as too large: what it would have changed is
    /// fetched again.
    fn eventDropped(self: *Store, h: *Host, e: api.EventDropped) void {
        log.line(h.who(), "event-dropped", "type={f} bytes={d}", .{ log.q(e.event_type), e.size });
        const r = refetch(e.event_type, e.session_id != null, e.block_id != null);
        if (r.sessions) _ = h.call("session.list", "{}", .session_list);
        if (r.session) if (e.session_id) |s| if (h.session(s) != null) {
            self.fetchView(h, s);
            h.fetchListed(s);
            if (r.block) if (e.block_id) |b| switch (if (h.heldBlock(s, b)) |held| held.kind else api.kindOf(e.creator_name)) {
                .terminal => {
                    if (h.facts.getPtr(b)) |f| f.seeded = false;
                    self.seed(h, s, b);
                },
                .audio => self.seedAudio(h, s, b, true),
                .tunnel => {
                    const owner = if (h.facts.getPtr(b)) |f| f.asked_owner else null;
                    if (h.facts.getPtr(b)) |f| f.freeTunnel(self.alloc);
                    self.seedTunnel(h, s, b, owner);
                },
                .other => {},
            };
        };
        if (r.hosts and h.listed_id.len == 0) _ = h.call("hosts.list", "{}", .hosts_list);
        if (r.keymap) self.fetchKeymap(h);
    }

    /// seq is the answer's: the last event rex had queued when it started.
    fn answered(self: *Store, h: *Host, request_id: u64, purpose: Purpose, body: []const u8, a: std.mem.Allocator, rx_ns: u64, seq: u64) !void {
        switch (purpose) {
            .none => {},
            .session_list, .refresh => {
                const list = try api.parse(api.AttachAll, a, body);
                try self.reconcile(h, list.sessions orelse &.{});
                for (h.sessions.items) |s| if (purpose == .refresh or h.views.get(s.id) == null) {
                    self.fetchView(h, s.id);
                    h.fetchListed(s.id);
                };
            },
            .attach => |s| {
                try self.putAttached(h, s, body);
                if (h.attached) |at| if (at.eql(s)) {
                    h.joined = s;
                };
            },
            .view => |s| {
                const got = try holdParsed(self.alloc, HeldView, api.View, body);
                got.held.view = got.parsed;
                self.putView(h, s, got.held);
            },
            .list_blocks => |l| {
                defer if (l.again) h.fetchListed(l.session);
                const s = l.session;
                const got = try holdParsed(self.alloc, HeldListed, api.ListBlocks, body);
                const held = got.held;
                held.blocks = got.parsed.blocks orelse &.{};
                if (h.session(s) == null) return freeHeld(self.alloc, held);
                const old = try h.listed.fetchPut(self.alloc, s, held);
                if (old) |o| self.dropListed(h, o.value);
                for (held.blocks) |b| if (b.block_id) |id| switch (b.kind()) {
                    .terminal => self.seed(h, s, id),
                    .tunnel => self.seedTunnel(h, s, id, b.owner),
                    .audio => self.seedAudio(h, s, id, false),
                    .other => {},
                };
                self.changed();
            },
            .hosts_list => {
                const hash = try control.rawField(a, body, "hash");
                try replace(self.alloc, &h.hosts_body, body);
                try replace(self.alloc, &h.hosts_hash, std.mem.trim(u8, hash orelse "", "\""));
                if (h.key) |key| try self.hosts_answers.append(self.alloc, key);
                h.hosts_gen +%= 1;
            },
            .keymap => {
                const cfg = try control.rawField(a, body, "config");
                const hash = if (cfg) |held| try control.rawField(a, held, "hash") else null;
                try replace(self.alloc, &h.keymap_text, body);
                try replace(self.alloc, &h.keymap_hash, std.mem.trim(u8, hash orelse "", "\""));
                h.keymap_gen +%= 1;
                self.changed();
            },
            .keymap_beneath => {
                // This host's own keys for each recorded action, for the layer it is sent.
                var km = keymap.Keymap.parse(self.alloc, body) catch return self.askKeymap(h, &.{});
                defer km.deinit();
                const layer = shortcuts.layerFor(a, self.recorded, &km) catch return;
                self.askKeymap(h, &.{layer});
            },
            .fact => |f| try self.factAnswer(h, f.block, f.kind, body, a, seq),
            .reply => |r| {
                const held = try self.alloc.dupe(u8, body);
                errdefer self.alloc.free(held);
                try h.outcomes.append(self.alloc, .{ .owner = r.owner, .id = request_id, .result = .{ .ok = held } });
            },
            .relay => |r| self.relayed(r, .{ .result = body }),
            .key, .act => {},
            .client_list => {
                const list = try api.parse(struct { clients: ?[]const ClientSeen = null }, a, body);
                h.dropClients();
                for (list.clients orelse &.{}) |cl| try h.putClient(cl);
                h.clients_known = true;
                self.changed();
            },
            .server_version => {
                try replace(self.alloc, &h.instance.version, body);
                self.changed();
            },
            .creators => {
                try replace(self.alloc, &h.creators, body);
                var flavors: std.EnumSet(rex_audio.Flavor) = .empty;
                for ((try api.parse(api.BlockCreators, a, body)).creators orelse &.{}) |cr| if (api.kindOf(cr.name) == .audio) for (cr.flavors orelse &.{}) |fl| if (rex_audio.Flavor.of(fl.flavor)) |known| flavors.insert(known);
                h.audio_flavors = flavors;
                self.changed();
            },
            .plugins => {
                const got = try holdParsed(self.alloc, HeldPlugins, api.ServerStatus, body);
                got.held.status = got.parsed;
                self.putPlugins(h, got.held);
            },
            .probe => h.probe.answered(rx_ns),
            .check => |k| try self.checkAnswer(h, k.serial, k.part, body, a, rx_ns),
            .ticket => |b| {
                const got = try std.json.parseFromSliceLeaky(struct { ticket: []const u8 }, a, body, .{ .ignore_unknown_fields = true });
                const ticket = data.decodeTicket(got.ticket) catch |err| blk: {
                    log.line(h.who(), "path", "block={f} step=connect_failed err={t}", .{ b, err });
                    break :blk null;
                };
                if (ticket != null) log.line(h.who(), "path", "block={f} step=connect_answered", .{b});
                try h.tickets.append(self.alloc, .{ .block = b, .ticket = ticket, .rx_ns = rx_ns });
                self.changed();
            },
        }
    }

    fn putPlugins(self: *Store, h: *Host, held: *HeldPlugins) void {
        if (h.plugins) |old| if (old.status.plugins_generation > held.status.plugins_generation) return freeHeld(self.alloc, held);
        h.dropPlugins();
        h.plugins = held;
        self.changed();
    }

    fn checkAnswer(self: *Store, h: *Host, serial: u32, part: CheckPart, body: []const u8, a: std.mem.Allocator, rx_ns: u64) !void {
        const ch = &h.checking;
        if (serial != ch.serial) return;
        ch.done.insert(part);
        switch (part) {
            .version => ch.version_ns = rx_ns -| ch.sent_ns,
            .modes => {
                const Mode = struct { number: u32, ansi: bool = false, set: bool };
                const got = try api.parse(struct { screen: []const u8 = "primary", modes: ?[]const Mode = null }, a, body);
                ch.alternate = std.mem.eql(u8, got.screen, "alternate");
                ch.sync = for (got.modes orelse &.{}) |m| {
                    if (m.number == 2026 and !m.ansi) break m.set;
                } else false;
            },
            .process => {
                const got = try api.parse(struct { last_exit: ?struct { exit_code: i64 } = null, foreground: ?struct { name: []const u8 = "" } = null }, a, body);
                if (got.foreground) |f| ch.process = .of(f.name);
                if (got.last_exit) |e| ch.exit_code = e.exit_code;
            },
            .format => {
                const got = try api.parse(struct { content: []const u8 }, a, body);
                h.dropCheck();
                ch.text = try self.alloc.dupe(u8, got.content);
            },
        }
    }

    pub fn putAttached(self: *Store, h: *Host, s: api.SessionId, body: []const u8) !void {
        const got = try holdParsed(self.alloc, HeldView, api.Attach, body);
        got.held.view = got.parsed.view;
        log.line(h.who(), "path", "step=attach_answered session={f} revision={d}", .{ s, got.held.view.revision });
        if (got.parsed.client_id) |c| h.client_id = c;
        self.putView(h, s, got.held);
    }

    fn putView(self: *Store, h: *Host, s: api.SessionId, held: *HeldView) void {
        if (h.session(s) == null) return freeHeld(self.alloc, held);
        const gop = h.views.getOrPutValue(self.alloc, s, .{}) catch return freeHeld(self.alloc, held);
        const slot = gop.value_ptr;
        const old = slot.held;
        if (old) |o| if (o.view.revision > held.view.revision) return freeHeld(self.alloc, held);
        slot.held = held;
        if (old) |o| {
            self.forgetPanes(h, o);
            held.before = o.before orelse o;
            o.before = null;
            if (held.before != o) freeHeld(self.alloc, o);
        }
        log.line(h.who(), "view", "session={f} revision={d}", .{ s, held.view.revision });
        for (held.view.windowList()) |w| for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (b.kind() == .terminal) self.seed(h, s, id);
        self.changed();
        if (slot.want > held.view.revision) self.fetchView(h, s);
    }

    /// Asks for the host's keymap. With shortcuts recorded it asks first
    /// without them: the layer's removals are the keys that host binds the
    /// actions to, which another host's init.lua may not.
    pub fn fetchKeymap(self: *Store, h: *Host) void {
        if (self.recorded.len == 0) return self.askKeymap(h, &.{});
        const args = keymap.encodeDefaults(self.alloc, &.{}) catch return;
        defer self.alloc.free(args);
        _ = h.call("client.keymap", args, .keymap_beneath);
    }

    fn askKeymap(self: *Store, h: *Host, overrides: []const keymap.Layer) void {
        const args = keymap.encodeDefaults(self.alloc, overrides) catch return;
        defer self.alloc.free(args);
        _ = h.call("client.keymap", args, .keymap);
    }

    /// Asks for a session's view unless the pending table holds one asked;
    /// its slot marks it asked for, so a session.list answer asks no more.
    pub fn fetchView(self: *Store, h: *Host, s: api.SessionId) void {
        _ = h.views.getOrPutValue(self.alloc, s, .{}) catch return;
        if (h.asking(.view, s) != null) return;
        _ = h.callWith("session.view", .{ .session_id = s }, .{ .view = s });
    }

    fn seed(self: *Store, h: *Host, s: api.SessionId, block: api.BlockId) void {
        const gop = h.facts.getOrPutValue(self.alloc, block, .{}) catch return;
        if (gop.value_ptr.seeded) return;
        gop.value_ptr.seeded = true;
        inline for (.{ .title, .process, .pwd, .program_status }) |kind| {
            _ = h.screenCall(@tagName(kind), s, block, api.NoArgs{}, .{ .fact = .{ .block = block, .kind = kind } });
        }
        if (h.hasTerminalCreator(s, block)) _ = h.screenCall("ports", s, block, api.NoArgs{}, .{ .fact = .{ .block = block, .kind = .ports } });
    }

    fn seedTunnel(self: *Store, h: *Host, s: api.SessionId, block: api.BlockId, owner: ?api.ClientId) void {
        const gop = h.facts.getOrPutValue(self.alloc, block, .{}) catch return;
        if (gop.value_ptr.tunnel != null and std.meta.eql(gop.value_ptr.asked_owner, owner)) return;
        gop.value_ptr.asked_owner = owner;
        _ = h.blockCall("com.superlogical.tunnel.info", s, block, api.NoArgs{}, .{ .fact = .{ .block = block, .kind = .tunnel } });
    }

    fn seedAudio(self: *Store, h: *Host, s: api.SessionId, block: api.BlockId, again: bool) void {
        const gop = h.facts.getOrPutValue(self.alloc, block, .{}) catch return;
        if (gop.value_ptr.audio.len > 0 and !again) return;
        _ = h.blockCall("com.superlogical.audio.status", s, block, api.NoArgs{}, .{ .fact = .{ .block = block, .kind = .audio } });
    }

    fn addSession(self: *Store, h: *Host, id: api.SessionId, label: []const u8) !void {
        if (h.session(id) != null) return;
        const s: Session = .{ .id = id, .label = try self.alloc.dupe(u8, label) };
        try h.sessions.append(self.alloc, s);
        self.changed();
    }

    fn event(self: *Store, h: *Host, kind: []const u8, payload: []const u8, seq: u64, a: std.mem.Allocator) !void {
        if (std.mem.eql(u8, kind, "session_event")) return self.sessionEvent(h, try api.parse(api.SessionEvent, a, payload), seq, a);
        if (std.mem.eql(u8, kind, "session_created")) {
            const e = try api.parse(api.SessionCreated, a, payload);
            try self.addSession(h, e.session.session_id, e.session.label);
            self.fetchView(h, e.session.session_id);
            h.fetchListed(e.session.session_id);
            return;
        }
        if (std.mem.eql(u8, kind, "session_destroyed")) {
            const e = try api.parse(api.SessionOnly, a, payload);
            const i = h.sessionIndex(e.session_id) orelse return;
            self.alloc.free(h.sessions.orderedRemove(i).label);
            self.forgetSession(h, e.session_id);
            return;
        }
        if (std.mem.eql(u8, kind, "session_moved")) {
            const e = try api.parse(api.SessionMoved, a, payload);
            const i = h.sessionIndex(e.session_id) orelse return;
            const s = h.sessions.orderedRemove(i);
            const at = if (e.before_session_id) |b| h.sessionIndex(b) orelse h.sessions.items.len else h.sessions.items.len;
            try h.sessions.insert(self.alloc, at, s);
            self.changed();
            return;
        }
        if (std.mem.eql(u8, kind, "hosts_changed")) {
            const e = try api.parse(api.HostsChanged, a, payload);
            if (h.listed_id.len == 0 and !std.mem.eql(u8, e.hash, h.hosts_hash)) _ = h.call("hosts.list", "{}", .hosts_list);
            return;
        }
        if (std.mem.eql(u8, kind, "keymap_changed")) {
            const e = try std.json.parseFromSliceLeaky(struct { hash: []const u8 = "" }, a, payload, .{ .ignore_unknown_fields = true });
            if (h.awaits("client.keymap") or !std.mem.eql(u8, e.hash, h.keymap_hash)) self.fetchKeymap(h);
            return;
        }
        if (std.mem.eql(u8, kind, "client_joined") or std.mem.eql(u8, kind, "client_changed")) {
            try h.putClient((try api.parse(struct { client: ClientSeen }, a, payload)).client);
            self.changed();
            return;
        }
        if (std.mem.eql(u8, kind, "client_left")) {
            const e = try api.parse(struct { client_id: api.ClientId }, a, payload);
            if (h.clients.fetchRemove(e.client_id)) |gone| self.alloc.free(gone.value);
            self.changed();
            return;
        }
        if (std.mem.eql(u8, kind, "block_creators_changed")) {
            _ = h.call("block_creator.list", "{}", .creators);
            return;
        }
        if (std.mem.eql(u8, kind, "plugins_changed")) {
            _ = h.call("server.status", "{}", .plugins);
            return;
        }
        if (std.mem.eql(u8, kind, "event_dropped")) return self.eventDropped(h, try api.parse(api.EventDropped, a, payload));
        if (std.mem.eql(u8, kind, "client_call_requested")) return self.relay(h, payload, a);
        try h.raised.append(self.alloc, .{ .type = try self.alloc.dupe(u8, kind), .payload = try self.alloc.dupe(u8, payload) });
        self.changed();
    }

    /// client.action's servers: every other host that is up, by its name
    /// and its key; one whose key isn't known has no id to give. A name
    /// already listed is left out.
    pub fn servers(self: *const Store, a: std.mem.Allocator, except: *const Host) error{OutOfMemory}![]const Server {
        var list: std.ArrayList(Server) = .empty;
        for (self.hosts.items) |h| {
            if (h == except or !h.isUp() or h.name.len == 0) continue;
            const key = h.key orelse continue;
            if (for (list.items) |held| {
                if (std.mem.eql(u8, held.name, h.name)) break true;
            } else false) continue;
            try list.append(a, .{ .name = h.name, .id = self.keyText(key) });
        }
        return list.items;
    }

    pub const RelayTarget = union(enum) { host: *Host, refuse: [2][]const u8 };

    pub fn relayTarget(self: *const Store, a: std.mem.Allocator, from: *const Host, id: []const u8) RelayTarget {
        const key = self.knownKey(id);
        for (self.hosts.items) |h| if (h != from and key != null and h.key == key) {
            if (!h.isUp()) return .{ .refuse = .{ "conflict", std.fmt.allocPrint(a, "{s} is not connected", .{h.name}) catch "the server is not connected" } };
            return .{ .host = h };
        };
        return .{ .refuse = .{ "not_found", std.fmt.allocPrint(a, "no server {s}", .{id}) catch "no such server" } };
    }

    fn relay(self: *Store, from: *Host, payload: []const u8, a: std.mem.Allocator) !void {
        const e = try std.json.parseFromSliceLeaky(struct { call_id: []const u8, server: []const u8 = "", method: []const u8 = "" }, a, payload, .{ .ignore_unknown_fields = true });
        if (from.actions_pending == 0) {
            _ = from.call("client.reply", try prompts.refuse(a, e.call_id, "refused", "no action this client started is running"), .none);
            return;
        }
        if (std.mem.eql(u8, e.method, "server.plugin_restart")) {
            _ = from.call("client.reply", try prompts.refuse(a, e.call_id, "refused", "only a person restarts a plugin"), .none);
            return;
        }
        const to = switch (self.relayTarget(a, from, e.server)) {
            .host => |held| held,
            .refuse => |why| {
                _ = from.call("client.reply", try prompts.refuse(a, e.call_id, why[0], why[1]), .none);
                return;
            },
        };
        const args = try control.rawField(a, payload, "args") orelse "null";
        const id = try self.alloc.dupe(u8, e.call_id);
        if (to.call(e.method, if (std.mem.eql(u8, args, "null")) "{}" else args, .{ .relay = .{ .from = from, .gen = from.link.up_gen orelse 0, .call_id = id } }) != null) return;
        self.alloc.free(id);
        _ = from.call("client.reply", try prompts.refuse(a, e.call_id, "conflict", try std.fmt.allocPrint(a, "{s} is not connected", .{to.name})), .none);
    }

    const Relayed = union(enum) { result: []const u8, failed: [2][]const u8 };

    /// Answers a relayed call on the host that asked, while it is the same
    /// connection; the call_id goes.
    fn relayed(self: *Store, r: Relay, outcome: Relayed) void {
        defer self.alloc.free(r.call_id);
        for (self.hosts.items) |held| if (held == r.from) {
            if (!held.isUp() or held.link.up_gen != r.gen) return;
            var arena = std.heap.ArenaAllocator.init(self.alloc);
            defer arena.deinit();
            const text = switch (outcome) {
                .result => |body| prompts.reply(arena.allocator(), r.call_id, body),
                .failed => |why| prompts.refuse(arena.allocator(), r.call_id, why[0], why[1]),
            } catch return;
            _ = held.call("client.reply", text, .none);
            return;
        };
    }

    fn endRelays(self: *Store, h: *Host) void {
        var buf: [160]u8 = undefined;
        const why = std.fmt.bufPrint(&buf, "{s} is not connected", .{h.name}) catch "the server is not connected";
        var it = h.pending.valueIterator();
        while (it.next()) |p| switch (p.purpose) {
            .relay => |r| {
                p.purpose = .none;
                self.relayed(r, .{ .failed = .{ "conflict", why } });
            },
            else => {},
        };
    }

    fn sessionEvent(self: *Store, h: *Host, e: api.SessionEvent, seq: u64, a: std.mem.Allocator) !void {
        const s = e.session_id;
        const kind = e.event.type;
        const payload = e.event.payload;
        if (std.mem.eql(u8, kind, "session_view_changed")) {
            const rev = (try api.parseValue(api.Revision, a, payload)).revision;
            // A detach or a place changes the view and the list's placement
            // alike: the list is asked whatever revision the view holds.
            h.fetchListed(s);
            const gop = try h.views.getOrPutValue(self.alloc, s, .{});
            const slot = gop.value_ptr;
            const held_rev: u64 = if (slot.held) |held| held.view.revision else 0;
            if (rev <= held_rev and slot.held != null) return;
            slot.want = @max(slot.want, rev);
            self.fetchView(h, s);
        } else if (std.mem.eql(u8, kind, "session_label_changed")) {
            const label = (try api.parseValue(api.Label, a, payload)).label;
            const i = h.sessionIndex(s) orelse return;
            try replace(self.alloc, &h.sessions.items[i].label, label);
            self.changed();
        } else if (std.mem.eql(u8, kind, "block_created") or std.mem.eql(u8, kind, "block_closed") or std.mem.eql(u8, kind, "block_owner_changed")) {
            h.fetchListed(s);
            // Who owns a block, and so sizes it: nom.log names this client as me.
            if (std.mem.eql(u8, kind, "block_owner_changed")) {
                const o = try api.parseValue(api.OwnerChanged, a, payload);
                log.line(h.who(), "owner", "session={f} block={f} owner={?f} previous={?f} reason={f} me={?f}", .{ s, o.block_id, o.owner, o.previous, log.q(o.reason), h.client_id });
            }
            if (std.mem.eql(u8, kind, "block_closed")) {
                const gone = try api.parseValue(api.BlockClosed, a, payload);
                const persons = if (h.typed) |t| std.mem.eql(u8, gone.reason, "exit") and t.block.eql(gone.block_id) and self.now() -| t.at_ns <= typed_exit_ns else false;
                if (persons) h.exited = s else if (std.meta.eql(h.exited, s)) h.exited = null;
                self.forgetGone(h, gone.block_id);
                self.changed();
            }
        } else if (std.mem.eql(u8, kind, "block_event")) {
            const be = try api.parseValue(api.BlockEvent, a, payload);
            try self.blockEvent(h, s, be, seq, a);
        }
    }

    fn blockEvent(self: *Store, h: *Host, s: api.SessionId, be: api.BlockEvent, seq: u64, a: std.mem.Allocator) !void {
        const name = be.name;
        const gop = try h.facts.getOrPutValue(self.alloc, be.block_id, .{});
        const f = gop.value_ptr;
        if (std.meta.stringToEnum(StatusEvent, name)) |kind| return self.statusEvent(h, be.block_id, f, kind, be.payload, seq, a);
        if (std.mem.eql(u8, name, "title_changed")) {
            const p = try api.parseValue(Titled, a, be.payload);
            try replace(self.alloc, &f.title, p.title);
            try replace(self.alloc, &f.title_owner, if (p.owner) |o| o.name else "");
        } else if (std.mem.eql(u8, name, "status_changed") and api.kindOf(be.creator_name) == .audio) {
            try self.holdPayload(&f.audio, &f.audio_seq, be.payload, seq);
        } else if (std.mem.eql(u8, name, "pwd_changed")) {
            try replace(self.alloc, &f.pwd, (try api.parseValue(struct { pwd: []const u8 = "" }, a, be.payload)).pwd);
        } else if (std.mem.eql(u8, name, "process_changed")) {
            const p = try api.parseValue(struct { foreground: ?Proc = null }, a, be.payload);
            if (p.foreground) |fg| {
                try replace(self.alloc, &f.process, fg.label());
                try replace(self.alloc, &f.argv0, fg.argv0);
                try replace(self.alloc, &f.cwd, fg.cwd);
            }
        } else {
            if (std.mem.eql(u8, name, "ports_changed")) try self.holdPayload(&f.ports, &f.ports_seq, be.payload, seq);
            const text = try std.fmt.allocPrint(self.alloc, "{f}", .{std.json.fmt(.{ .session_id = s, .block_id = be.block_id, .name = name, .payload = be.payload }, .{})});
            try h.raised.append(self.alloc, .{ .type = try self.alloc.dupe(u8, "block_event"), .payload = text });
            self.changed();
            return;
        }
        self.changed();
    }

    fn holdPayload(self: *Store, slot: *[]u8, slot_seq: *u64, payload: std.json.Value, seq: u64) !void {
        const text = try std.fmt.allocPrint(self.alloc, "{f}", .{std.json.fmt(payload, .{})});
        self.alloc.free(slot.*);
        slot.* = text;
        slot_seq.* = seq;
    }

    /// A program status event. Ahead of the block's program_status answer it
    /// waits for it, as the answer, not an event, is the baseline; after it,
    /// it applies, and a move of the block's summary is listed in moves.
    fn statusEvent(self: *Store, h: *Host, block: api.BlockId, f: *Facts, kind: StatusEvent, payload: std.json.Value, seq: u64, a: std.mem.Allocator) !void {
        if (!f.status_known) {
            const text = try std.fmt.allocPrint(self.alloc, "{f}", .{std.json.fmt(payload, .{})});
            errdefer self.alloc.free(text);
            return f.held.append(self.alloc, .{ .seq = seq, .kind = kind, .payload = text });
        }
        const before = status.summary(f);
        switch (kind) {
            .program_status_changed => {
                const p = try api.parseValue(struct { id: []const u8 = "", record: ?api.Record = null }, a, payload);
                try setStatus(self.alloc, f, p.id, p.record orelse .{});
            },
            .program_status_removed => {
                const p = try api.parseValue(struct { ids: []const []const u8 = &.{} }, a, payload);
                for (p.ids) |id| removeStatus(self.alloc, f, id);
            },
            .progress_report => {
                const p = try api.parseValue(struct { state: []const u8 = "", progress: ?i64 = null }, a, payload);
                const state = std.meta.stringToEnum(@FieldType(Facts.Osc94, "state"), p.state);
                if (state == null and !std.mem.eql(u8, p.state, "remove")) return;
                f.osc94 = if (state) |s_| .{ .state = s_, .progress = if (p.progress) |v| @intCast(std.math.clamp(v, 0, 100)) else null } else null;
            },
        }
        self.changed();
        const after = status.summary(f);
        if (after != before) try self.moves.append(self.alloc, .{ .host = h, .block = block, .before = before, .now = after });
    }

    /// The block's answer landed with seq `answered`, or none is coming (0):
    /// what waited for it applies on top, but for a report at or below that
    /// seq, which the answer holds (rex's API reference, "Combining Results With
    /// Events"). OSC 9;4 is in no answer, so it applies whatever its seq.
    fn release(self: *Store, h: *Host, block: api.BlockId, f: *Facts, answered_seq: u64) !void {
        f.status_known = true;
        const held = try f.held.toOwnedSlice(self.alloc);
        defer {
            for (held) |e| self.alloc.free(e.payload);
            self.alloc.free(held);
        }
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        for (held) |e| if (e.kind == .progress_report or e.seq > answered_seq) {
            try self.statusEvent(h, block, f, e.kind, try std.json.parseFromSliceLeaky(std.json.Value, a, e.payload, .{}), e.seq, a);
        };
    }

    fn factAnswer(self: *Store, h: *Host, block: api.BlockId, kind: FactKind, body: []const u8, a: std.mem.Allocator, seq: u64) !void {
        const f = h.facts.getPtr(block) orelse return;
        switch (kind) {
            .title => {
                const p = try api.parse(Titled, a, body);
                try replace(self.alloc, &f.title, p.title);
                try replace(self.alloc, &f.title_owner, if (p.owner) |o| o.name else "");
            },
            .pwd => try replace(self.alloc, &f.pwd, (try api.parse(struct { pwd: []const u8 = "" }, a, body)).pwd),
            .process => {
                const p = try api.parse(struct { foreground: ?Proc = null, child: ?Proc = null, home: []const u8 = "" }, a, body);
                if (p.foreground orelse p.child) |fg| {
                    try replace(self.alloc, &f.process, fg.label());
                    try replace(self.alloc, &f.argv0, fg.argv0);
                    try replace(self.alloc, &f.cwd, fg.cwd);
                }
                try replace(self.alloc, &f.home, p.home);
            },
            .program_status => {
                const p = try api.parse(struct { records: []const api.Record = &.{} }, a, body);
                f.clearStatus(self.alloc);
                for (p.records) |r| try setStatus(self.alloc, f, r.id, r);
                try self.release(h, block, f, seq);
            },
            .tunnel => try f.setTunnel(self.alloc, try api.parse(api.TunnelInfo, a, body)),
            .audio => if (seq >= f.audio_seq) try replace(self.alloc, &f.audio, body),
            .ports => if (seq >= f.ports_seq) try replace(self.alloc, &f.ports, body),
        }
        self.changed();
    }
};

/// What to fetch again for an event rex dropped (rex's API reference, event_dropped):
/// the session it was about, with the block's facts for a block_event; else
/// the server-wide state its type is about. The client_* requests can't be
/// fetched: rex's own timeout ends them.
pub const Refetch = packed struct(u5) { session: bool = false, block: bool = false, sessions: bool = false, hosts: bool = false, keymap: bool = false };

pub fn refetch(event_type: []const u8, has_session: bool, has_block: bool) Refetch {
    for ([_][]const u8{ "session_created", "session_destroyed", "session_moved" }) |t| if (std.mem.eql(u8, event_type, t)) return .{ .sessions = true };
    if (has_session) return .{ .session = true, .block = has_block and std.mem.eql(u8, event_type, "block_event") };
    if (std.mem.eql(u8, event_type, "hosts_changed")) return .{ .hosts = true };
    if (std.mem.eql(u8, event_type, "keymap_changed")) return .{ .keymap = true };
    return .{};
}

fn sameTries(held: []const endpoint.Try, read: endpoint.ListedDial) bool {
    const t = switch (read) {
        .tries => |t| t,
        .none => return false,
    };
    if (t.len != held.len) return false;
    for (t.buf[0..t.len], held) |want, h| switch (h) {
        .unix => |path| if (want != .unix or !std.mem.eql(u8, path, want.unix)) return false,
        .ssh => |address| if (want != .ssh or !std.mem.eql(u8, address, want.ssh)) return false,
        .tcp => |ht| if (want != .tcp or ht.port != want.tcp.port or ht.tls != want.tcp.tls or !std.mem.eql(u8, ht.host, want.tcp.host)) return false,
    };
    return true;
}

test "a listed host keeps its link only while its entry dials the same endpoints" {
    const held = [_]endpoint.Try{.{ .tcp = .{ .host = "127.0.0.1", .port = 47390, .tls = false } }};
    try std.testing.expect(sameTries(&held, endpoint.listedDial(&.{"http://127.0.0.1:47390"}, false)));
    try std.testing.expect(!sameTries(&held, endpoint.listedDial(&.{"http://127.0.0.1:47391"}, false)));
    try std.testing.expect(!sameTries(&held, endpoint.listedDial(&.{ "http://127.0.0.1:47390", "http://10.0.0.2:7297" }, false)));
    try std.testing.expect(!sameTries(&held, endpoint.listedDial(&.{"unix:///tmp/rex.sock"}, false)));
    try std.testing.expect(!sameTries(&held, endpoint.listedDial(&.{"https://127.0.0.1:47390"}, false)));
    // A socket the local server lists is held by its path.
    const socket = [_]endpoint.Try{.{ .unix = "/tmp/rex.sock" }};
    try std.testing.expect(sameTries(&socket, endpoint.listedDial(&.{"unix:///tmp/rex.sock"}, true)));
    try std.testing.expect(!sameTries(&socket, endpoint.listedDial(&.{"unix:///tmp/other.sock"}, true)));
    try std.testing.expect(!sameTries(&socket, endpoint.listedDial(&.{"http://127.0.0.1:47390"}, true)));
    const ssh = [_]endpoint.Try{.{ .ssh = "ssh://me@studio" }};
    try std.testing.expect(sameTries(&ssh, endpoint.listedDial(&.{"ssh://me@studio"}, false)));
    try std.testing.expect(!sameTries(&ssh, endpoint.listedDial(&.{"ssh://you@studio"}, false)));
    try std.testing.expect(!sameTries(&ssh, endpoint.listedDial(&.{"unix:///tmp/rex.sock"}, true)));
}

test "a hosts list drops each listed host it no longer names and keeps the window's own; a socket it lists is dialled only when the server is dialled over a socket; a disconnected host rests until it is connected, and its id leaves the list when rex stops naming it, and a host that rex renames is named so in the watchdog's stall lines; a host never up forgets why its last try failed at a Retry, a login or a question, a down sent before the Retry not bringing it back, and keeps it through a wake, while one that was up stays down" {
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{});
    var store = Store.init(failing.allocator(), .{ .func = @import("../rex/test_data.zig").noWake });
    defer store.deinit();
    const far = [_]endpoint.Try{.{ .tcp = .{ .host = "127.0.0.1", .port = 1, .tls = false } }};
    // The own host is dialled over TCP, as a remote server is.
    const own = try store.addHost("own", "", &far, .{});
    _ = try store.addHost("one", "host:one", &test_store.nowhere, .{});
    const two = try store.addHost("two", "host:two", &test_store.nowhere, .{});
    _ = try store.addHost("three", "host:three", &test_store.nowhere, .{});
    // A host taken out of the list owes nothing: the call it was making for
    // the own host's action is answered there, and its reply is lost.
    const own_conn = own.conn;
    own.conn = .up;
    own.link.up_gen = 1;
    two.link.up_gen = 1;
    const owner = store.open();
    const asked = two.call("session.create", "{}", .{ .reply = .{ .owner = owner } }).?;
    try std.testing.expect(two.call("server.version", "{}", .{ .relay = .{ .from = own, .gen = 1, .call_id = try store.alloc.dupe(u8, "relayed") } }) != null);
    // Entries nom can't dial are kept with why, in the list's order, and the
    // own host's entry is neither dialled nor refused.
    own.host_id = try store.alloc.dupe(u8, "own-id");
    const three_listed = "{\"hosts\":[{\"id\":\"host:sock\",\"label\":\"sock\",\"endpoints\":[\"unix:///tmp/r.sock\"]},{\"id\":\"host:own\",\"label\":\"me\",\"host_id\":\"own-id\",\"endpoints\":[\"/tmp/me.sock\"]},{\"id\":\"host:ssh\",\"label\":\"far\",\"endpoints\":[\"npipe://far\"]}]}";
    // A removal gone has no room for fails before the host leaves the list,
    // so the pump never frees a host the window still holds. The
    // fourth allocation is gone's: after the parse's, unlisted's and stale's.
    failing.fail_index = failing.alloc_index + 3;
    try std.testing.expectError(error.OutOfMemory, store.listHosts(own, three_listed));
    try std.testing.expectEqual(@as(usize, 4), store.hosts.items.len);
    failing.fail_index = std.math.maxInt(usize);
    try store.listHosts(own, three_listed);
    try std.testing.expectEqualSlices(*Host, &.{own}, store.hosts.items);
    try std.testing.expectEqual(@as(usize, 3), store.gone.items.len);
    try std.testing.expect(test_store.pendingId(own, "client.reply") != null);
    try std.testing.expectEqual(@as(usize, 1), two.outcomes.items.len);
    try std.testing.expectEqual(Outcome{ .owner = owner, .id = asked, .result = .lost }, two.outcomes.items[0]);
    try std.testing.expectEqual(@as(?u64, null), two.call("session.list", "{}", .none));
    store.close(owner);
    own.conn = own_conn;
    own.link.up_gen = null;
    // What nom keeps by their keys goes with them; the next pump clears the
    // list, as here.
    try std.testing.expectEqual(@as(usize, 3), store.unlisted.items.len);
    store.unlisted.clearRetainingCapacity();
    try std.testing.expectEqual(@as(usize, 2), store.refused.items.len);
    try std.testing.expectEqualStrings("sock", store.refused.items[0].label);
    try std.testing.expectEqualStrings("host:sock", store.refused.items[0].listed_id);
    try std.testing.expectEqual(endpoint.NoDial.socket_only, store.refused.items[0].why);
    try std.testing.expectEqual(endpoint.NoDial.unsupported_scheme, store.refused.items[1].why);
    try store.listHosts(own, "{\"hosts\":[]}");
    try std.testing.expectEqual(@as(usize, 0), store.refused.items.len);

    // Dialled over a socket here, the server's listed sockets are on this
    // computer too: the entry is a host, not a refusal.
    const local_own = try store.addHost("local", "", &test_store.nowhere, .{});
    try store.listHosts(local_own, "{\"hosts\":[{\"id\":\"host:sock\",\"label\":\"sock\",\"endpoints\":[\"unix:///nonexistent/nom-listed.sock\"]}]}");
    try std.testing.expectEqual(@as(usize, 0), store.refused.items.len);
    const listed = for (store.hosts.items) |h| {
        if (std.mem.eql(u8, h.listed_id, "host:sock")) break h;
    } else return error.TestNotListed;
    try std.testing.expectEqualStrings("/nonexistent/nom-listed.sock", listed.link.line.tries[0].unix);

    // A rename keeps the host, its link and its key: only its name changes.
    // New endpoints are another host, with the same key, so what is kept by
    // it stays: the place and the filter's choice (heldElsewhere).
    const key = listed.key.?;
    try std.testing.expectEqualStrings("host:sock", store.keyText(key));
    try store.listHosts(local_own, "{\"hosts\":[{\"id\":\"host:sock\",\"label\":\"sock2\",\"endpoints\":[\"unix:///nonexistent/nom-listed.sock\"]}]}");
    try std.testing.expect(store.hosts.items.len == 3 and store.hosts.items[2] == listed);
    try std.testing.expectEqualStrings("sock2", listed.name);
    try std.testing.expectEqualStrings("sock2", listed.pending_mark.who.host);
    try std.testing.expectEqual(key, listed.key.?);
    try store.listHosts(local_own, "{\"hosts\":[{\"id\":\"host:sock\",\"label\":\"sock2\",\"endpoints\":[\"unix:///nonexistent/other.sock\"]}]}");
    try std.testing.expect(store.hosts.items.len == 3 and store.hosts.items[2] != listed);
    try std.testing.expectEqual(key, store.hosts.items[2].key.?);
    try std.testing.expect(store.heldElsewhere(listed) and store.unlisted.items.len == 0);
    const relisted = store.hosts.items[2];
    // The host listed again is another object: the old one's handle finds
    // no host, though the key is the same.
    try std.testing.expectEqual(@as(?*Host, null), store.host(listed.handle));
    try std.testing.expectEqual(relisted, store.host(relisted.handle).?);

    // A host the person had disconnected is created paused and dials nothing.
    // host:gone's key was met in prefs.json, as its marks' would be.
    try store.disconnected.load(store.alloc, &.{ "host:resting", "host:gone" });
    const gone_key = (try store.keyOf("host:gone")).?;
    try store.listHosts(local_own, "{\"hosts\":[{\"id\":\"host:resting\",\"label\":\"resting\",\"endpoints\":[\"127.0.0.1:1\"]}]}");
    const resting = for (store.hosts.items) |h| {
        if (std.mem.eql(u8, h.listed_id, "host:resting")) break h;
    } else return error.TestNotListed;
    try std.testing.expect(resting.conn == .paused and resting.pausing);
    // rex no longer names host:gone, nor host:sock: neither is kept
    // disconnected, what nom keeps by their keys goes, and no host holds
    // host:sock's key now.
    try std.testing.expect(store.disconnected.has("host:resting") and !store.disconnected.has("host:gone"));
    try std.testing.expectEqualSlices(HostKey, &.{ gone_key, key }, store.unlisted.items);
    try std.testing.expect(!store.heldElsewhere(relisted));
    // What the thread sent before it said it rests is of the connection the
    // pause ended, and is ignored; its word that it rests ends the wait.
    store.apply(resting, .{ .down = .{ .reason = .refused, .since_wall_ms = 0 } });
    try std.testing.expect(resting.conn == .paused and resting.pausing);
    store.apply(resting, .paused);
    try std.testing.expect(resting.conn == .paused and !resting.pausing);
    store.woke();
    try std.testing.expect(!resting.link.line.retry_now.load(.acquire));
    store.apply(resting, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0, .failed = true } });
    store.retry(resting);
    try std.testing.expect(resting.link.line.retry_now.swap(false, .acq_rel));
    try std.testing.expect(resting.conn == .connecting);
    store.apply(resting, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0, .failed = true } });
    try std.testing.expect(resting.conn == .connecting);
    store.woke();
    try std.testing.expect(resting.link.line.retry_now.swap(false, .acq_rel));
    store.apply(resting, .{ .down = .{ .reason = .incompatible, .since_wall_ms = 0, .failed = true, .needs_retry = true, .retried = 2 } });
    try std.testing.expect(resting.conn == .down);
    store.woke();
    try std.testing.expect(!resting.link.line.retry_now.load(.acquire));
    _ = resting.link.line.retry_refused.swap(false, .acq_rel);
    store.apply(resting, .{ .down = .{ .reason = .ssh_login, .since_wall_ms = 0, .failed = true, .try_index = 1 } });
    try std.testing.expect(resting.conn == .down);
    try std.testing.expect(resting.dialTry().tcp.tls);
    try std.testing.expect(resting.troubleTry().tcp.tls);
    try store.disconnected.add(store.alloc, "host:ssh_words");
    const ssh_words = try store.addHost("ssh words", "host:ssh_words", &.{ .{ .tcp = .{ .host = "127.0.0.1", .port = 1, .tls = true } }, .{ .ssh = "ssh://pi.4" } }, .{});
    store.apply(ssh_words, .paused);
    store.apply(ssh_words, .{ .down = .{ .reason = .ssh_login, .since_wall_ms = 0, .failed = true, .try_index = 1 } });
    try std.testing.expect(ssh_words.dialTry() == .tcp);
    try std.testing.expectEqualStrings("ssh://pi.4", ssh_words.troubleTry().ssh);
    store.woke();
    try std.testing.expect(resting.link.line.retry_now.swap(false, .acq_rel));
    try std.testing.expect(!resting.link.line.retry_refused.load(.acquire));
    try std.testing.expect(resting.conn == .down);

    var clock: test_store.FakeNs = .{ .ns = 7 };
    store.clock = .{ .ctx = &clock, .func = test_store.FakeNs.read };
    const started: rex.In = .{ .login = .{ .started = true, .text = @constCast("one\ntwo") } };
    store.apply(resting, .{ .login = .{ .started = false, .text = @constCast("late") } });
    try std.testing.expect(resting.login == null);
    store.dirty = false;
    store.apply(resting, started);
    try std.testing.expect(store.dirty);
    try std.testing.expect(resting.conn == .connecting);
    try std.testing.expectEqual(@as(u64, 7), resting.login.?.since_ns);
    store.woke();
    try std.testing.expect(!resting.link.line.retry_now.load(.acquire));
    store.apply(resting, .{ .login = .{ .started = false, .text = @constCast("3\n4\n5\n6\n7\n8\n9\n10\n11") } });
    try std.testing.expectEqualStrings("two\n3\n4\n5\n6\n7\n8\n9\n10\n11", resting.login.?.text);
    store.apply(resting, .{ .login = .{ .started = false, .text = @constCast(&@as([1995]u8, @splat('x'))) } });
    try std.testing.expectEqual(@as(usize, 1998), resting.login.?.text.len);
    resting.login.?.told = true;
    clock.ns = 9;
    store.apply(resting, started);
    try std.testing.expect(!resting.login.?.told);
    try std.testing.expectEqual(@as(u64, 9), resting.login.?.since_ns);
    store.retry(resting);
    try std.testing.expect(resting.link.line.retry_now.swap(false, .acq_rel));
    _ = resting.link.line.retry_refused.swap(false, .acq_rel);
    store.apply(resting, .{ .login = null });
    try std.testing.expect(resting.login == null);
    store.apply(resting, started);
    store.apply(resting, .{ .down = .{ .reason = .ssh_login_unfinished, .since_wall_ms = 0, .failed = true } });
    try std.testing.expect(resting.login == null);
    var asleep: test_store.FakeNs = .{ .ns = 100 };
    store.asleep_clock = .{ .ctx = &asleep, .func = test_store.FakeNs.read };
    const question: rex.In = .{ .question = .{ .serial = 4, .try_index = 1, .asked = .{ .confirms = false, .why = .wrong_answer, .text = @constCast("Answer \x1b[1mthis:\n\n\u{3164}\u{2065}\u{fff0}\u{1d173} \nssh asks:\n\nPIN: ") } } };
    store.dirty = false;
    try std.testing.expect(!ssh_words.known());
    store.apply(ssh_words, question);
    try std.testing.expect(ssh_words.conn == .connecting);
    try std.testing.expect(ssh_words.known());
    try std.testing.expect(store.dirty);
    try std.testing.expectEqual(ssh_words, store.waits_changed.items[store.waits_changed.items.len - 1]);
    try std.testing.expectEqualStrings("ssh://pi.4", ssh_words.question.?.address);
    try std.testing.expectEqual(.ssh, ssh_words.question.?.asks);
    try std.testing.expectEqualStrings("Answer [1mthis:\nssh asks:\nPIN:", ssh_words.question.?.text);
    try std.testing.expectEqual(.wrong_answer, ssh_words.question.?.why);
    try std.testing.expectEqual(@as(u64, 100), ssh_words.question.?.asked_ns);
    _ = ssh_words.link.line.retry_now.swap(false, .acq_rel);
    store.woke();
    try std.testing.expect(!ssh_words.link.line.retry_now.load(.acquire));
    store.answer(ssh_words, 3, "stale");
    try std.testing.expect(ssh_words.question != null);
    store.answer(ssh_words, 4, "aaa");
    try std.testing.expect(ssh_words.question == null);
    ssh_words.ever_up = true;
    ssh_words.conn = .{ .down = .{ .reason = .ssh_login, .since_wall_ms = 0, .failed = true, .try_index = 1 } };
    store.apply(ssh_words, question);
    try std.testing.expect(ssh_words.conn == .down);
    store.answer(ssh_words, 4, "aaa");
    try std.testing.expect(!ssh_words.conn.down.failed);
    for ([_]struct { after: u64, given: ssh_tunnel.Reply }{
        .{ .after = hosts.question_stale_after_ns - 1, .given = .answered },
        .{ .after = hosts.question_stale_after_ns, .given = .answered_late },
    }) |case| {
        store.apply(ssh_words, question);
        ssh_words.link.line.shared.lock().asked = 4;
        ssh_words.link.line.shared.unlock();
        asleep.ns += case.after;
        store.answer(ssh_words, 4, "aaa");
        const given = ssh_words.link.line.shared.lock().answer.given;
        ssh_words.link.line.shared.unlock();
        try std.testing.expectEqual(@as(?ssh_tunnel.Reply, case.given), given);
    }
    store.apply(ssh_words, question);
    _ = ssh_words.link.line.retry_now.swap(false, .acq_rel);
    _ = ssh_words.link.line.retry_refused.swap(false, .acq_rel);
    store.waits_changed.clearRetainingCapacity();
    store.askAgain(ssh_words);
    try std.testing.expect(ssh_words.question == null);
    try std.testing.expect(ssh_words.link.line.retry_now.load(.acquire));
    try std.testing.expect(ssh_words.link.line.retry_refused.load(.acquire));
    try std.testing.expectEqualSlices(*Host, &.{ssh_words}, store.waits_changed.items);
    store.apply(ssh_words, question);
    store.apply(ssh_words, .{ .question = null });
    try std.testing.expect(ssh_words.question == null);
    store.apply(ssh_words, question);
    store.apply(ssh_words, .{ .down = .{ .reason = .ssh_cancelled, .since_wall_ms = 0, .failed = true, .try_index = 1 } });
    try std.testing.expect(ssh_words.question == null);
    store.apply(ssh_words, started);
    try store.disconnect(ssh_words);
    try std.testing.expect(ssh_words.login == null);
    const leaving = try store.addHost("leaving", "host:leaving", &test_store.nowhere, .{});
    store.apply(leaving, started);
    try store.listHosts(local_own, "{\"hosts\":[{\"id\":\"host:resting\",\"label\":\"resting\",\"endpoints\":[\"127.0.0.1:1\"]}]}");
    try std.testing.expectEqual(leaving, store.gone.items[store.gone.items.len - 1]);
    try std.testing.expect(leaving.login == null);

    store.retry(resting);
    try std.testing.expect(resting.link.line.retry_refused.swap(false, .acq_rel));
    resting.conn = .paused;
    // Connect before the link rests is resumed once it says so, and its
    // down from the old connection never reaches the host.
    store.connect(resting);
    try std.testing.expect(resting.conn == .connecting and !store.disconnected.has("host:resting"));
    try store.disconnect(resting);
    try std.testing.expect(resting.conn == .paused and resting.pausing and store.disconnected.has("host:resting"));
    // Still in the list, it holds its key alone: the place leaves it.
    try std.testing.expect(!store.heldElsewhere(resting));
    store.connect(resting);
    store.apply(resting, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0 } });
    try std.testing.expect(resting.conn == .connecting and resting.pausing);
    store.apply(resting, .paused);
    try std.testing.expect(resting.conn == .connecting and !resting.pausing);
    try store.disconnect(local_own);
    try std.testing.expect(local_own.conn != .paused);
    // A down, once it rests no more, is the host's again.
    store.apply(resting, .{ .down = .{ .reason = .refused, .since_wall_ms = 5, .retried = resting.link.line.retries.load(.acquire) } });
    try std.testing.expect(resting.conn == .down);

    // The own host leads, then the order the person gave, then the rest by
    // label; an id rex stops naming leaves the order.
    const listing = "{\"hosts\":[{\"id\":\"host:b\",\"label\":\"Beta\",\"endpoints\":[\"127.0.0.1:1\"]},{\"id\":\"host:g\",\"label\":\"gamma\",\"endpoints\":[\"127.0.0.1:1\"]},{\"id\":\"host:a\",\"label\":\"alpha\",\"endpoints\":[\"127.0.0.1:1\"]}]}";
    try store.listHosts(local_own, listing);
    for ([_][]const u8{ "own", "local", "alpha", "Beta", "gamma" }, store.hosts.items[0..5]) |want, h| try std.testing.expectEqualStrings(want, h.name);
    const seen = store.host_order.gen;
    var wakes: usize = 0;
    store.wake = .{ .ctx = &wakes, .func = test_store.countWake };
    try store.setHostOrder(&.{ "host:g", "host:a" });
    try std.testing.expectEqual(@as(usize, 1), wakes);
    try std.testing.expect(store.host_order.gen != seen);
    for ([_][]const u8{ "own", "local", "gamma", "alpha", "Beta" }, store.hosts.items[0..5]) |want, h| try std.testing.expectEqualStrings(want, h.name);
    try store.listHosts(local_own, "{\"hosts\":[{\"id\":\"host:b\",\"label\":\"Beta\",\"endpoints\":[\"127.0.0.1:1\"]},{\"id\":\"host:a\",\"label\":\"alpha\",\"endpoints\":[\"127.0.0.1:1\"]}]}");
    try std.testing.expectEqual(@as(usize, 1), store.host_order.items.items.len);
    for ([_][]const u8{ "own", "local", "alpha", "Beta" }, store.hosts.items[0..4]) |want, h| try std.testing.expectEqualStrings(want, h.name);
    store.apply(local_own, started);
}

fn answer(store: *Store, h: *Host, text: []const u8, rx_ms: u64) void {
    const held = store.alloc.dupe(u8, text) catch unreachable;
    defer store.alloc.free(held);
    store.apply(h, .{ .message = .{ .text = held, .rx_ns = rx_ms * std.time.ns_per_ms } });
}

test "a call's answer and lag are timed, the pending spell follows the oldest counted call, a drop rex answers once it has copied not among them, a failed data.connect is recorded, and dropped for a host the tab area doesn't show, the probe and Check Pane's answers are read, the ring keeps the traffic, a key that failed in Lua, a call made for the person's act and a reply's outcome are kept for the window, a down loses every reply still owed, and an owner that stops waiting takes its calls out of the table and hears nothing more" {
    const ms = std.time.ns_per_ms;
    var clock: test_store.FakeNs = .{ .ns = 1000 * ms };
    var store = Store.init(std.testing.allocator, .{ .func = @import("../rex/test_data.zig").noWake });
    store.clock = .{ .ctx = &clock, .func = test_store.FakeNs.read };
    defer store.deinit();
    const h = try store.addHost("a", "", &test_store.nowhere, .{});
    h.link.up_gen = 1;
    const mark = &h.pending_mark.mark;
    try std.testing.expect(h.call("client.action", "{}", .none) != null and h.call("client.key", "{}", .none) != null);
    try std.testing.expectEqual(watch.Phase.none, mark.read().outer);
    clock.ns = 1100 * ms;
    try std.testing.expect(h.call("session.view", "{}", .none) != null);
    try std.testing.expectEqual(watch.Word{ .outer = .pending, .label = .pending, .since_ms = 1100 }, mark.read());
    clock.ns = 1200 * ms;
    const block = api.testId(api.BlockId, 9);
    try std.testing.expect(h.call("data.connect", "{}", .{ .ticket = block }) != null);
    clock.ns = 1600 * ms;
    answer(&store, h, "{\"type\":\"response\",\"id\":\"3\",\"seq\":0,\"payload\":{}}", 1500);
    try std.testing.expectEqual(@as(u64, 400 * ms), h.answer.read().last);
    try std.testing.expectEqual(@as(u64, 100 * ms), h.lag.read().last);
    try std.testing.expectEqual(@as(u32, 1200), mark.read().since_ms);
    answer(&store, h, "{\"type\":\"response\",\"id\":\"1\",\"seq\":0,\"payload\":{}}", 1550);
    try std.testing.expectEqual(@as(u32, 0), h.actions_pending);
    try std.testing.expect(h.call("client.key", "{}", .none) != null);
    try std.testing.expectEqual(@as(u32, 1200), mark.read().since_ms);
    answer(&store, h, "{\"type\":\"response\",\"id\":\"4\",\"seq\":0,\"error\":{\"code\":\"not_found\",\"message\":\"gone\",\"status\":404}}", 1580);
    try std.testing.expectEqual(@as(u64, 380 * ms), h.answer.read().last);
    try std.testing.expectEqual(@as(usize, 1), h.tickets.items.len);
    try std.testing.expectEqual(Ticket{ .block = block, .ticket = null, .rx_ns = 1580 * ms }, h.tickets.items[0]);
    // Only the tab area's host's panes take answers: another host's go.
    store.keepTicketsOf(h.handle);
    try std.testing.expectEqual(@as(usize, 1), h.tickets.items.len);
    store.keepTicketsOf(null);
    try std.testing.expectEqual(@as(usize, 0), h.tickets.items.len);
    try std.testing.expectEqual(@as(u32, 1600), mark.read().since_ms);
    try std.testing.expectEqual(watch.Phase.pending, mark.read().outer);
    answer(&store, h, "{\"type\":\"response\",\"id\":\"5\",\"seq\":0,\"payload\":{}}", 1590);
    try std.testing.expectEqual(watch.Phase.none, mark.read().outer);
    try std.testing.expectEqual(@as(u64, 0), h.last_event_rx_ns);
    answer(&store, h, "{\"type\":\"event\",\"seq\":5,\"payload\":{\"type\":\"hosts_changed\",\"payload\":{}}}", 2000);
    try std.testing.expectEqual(@as(u64, 2000 * ms), h.last_event_rx_ns);
    try std.testing.expectEqual(@as(u64, 550 * ms), h.answer.read().max);

    // The probe: one at a time, timed to the host thread's receipt.
    h.conn = .up;
    clock.ns = 2100 * ms;
    const before = h.pending.count();
    h.sendProbe();
    h.sendProbe();
    try std.testing.expectEqual(before + 1, h.pending.count());
    answer(&store, h, "{\"type\":\"response\",\"id\":\"6\",\"seq\":0,\"payload\":{\"rex_version\":\"1\"}}", 2130);
    try std.testing.expectEqual(@as(?u64, 30 * ms), h.probe.rtt_ns);
    try std.testing.expectEqual(@as(u64, 0), h.probe.sent_ns);

    // Check Pane: an earlier check's answer is dropped, and a format too
    // large is read as such, and as no failure the person is told of.
    const session = api.testId(api.SessionId, 3);
    h.check(1, session, block);
    h.check(2, session, block);
    try std.testing.expect(!h.checking.complete());
    answer(&store, h, "{\"type\":\"response\",\"id\":\"10\",\"seq\":0,\"payload\":{\"content\":\"old\"}}", 2140);
    try std.testing.expectEqual(@as(?[]u8, null), h.checking.text);
    answer(&store, h, "{\"type\":\"response\",\"id\":\"11\",\"seq\":0,\"payload\":{\"rex_version\":\"1\"}}", 2104);
    answer(&store, h, "{\"type\":\"response\",\"id\":\"12\",\"seq\":0,\"payload\":{\"screen\":\"alternate\",\"modes\":[{\"name\":\"a\",\"number\":2026,\"ansi\":true,\"set\":false},{\"name\":\"synchronized_output\",\"number\":2026,\"set\":true}]}}", 2150);
    answer(&store, h, "{\"type\":\"response\",\"id\":\"13\",\"seq\":0,\"payload\":{\"last_exit\":null,\"foreground\":{\"pid\":9,\"user_id\":0,\"name\":\"zsh\"}}}", 2150);
    try std.testing.expect(!h.checking.complete());
    answer(&store, h, "{\"type\":\"response\",\"id\":\"14\",\"seq\":0,\"error\":{\"code\":\"too_large\",\"message\":\"big\",\"status\":413}}", 2160);
    const ch = h.checking;
    try std.testing.expect(ch.complete() and ch.too_large and ch.sync.? and ch.alternate.?);
    try std.testing.expectEqual(@as(?u64, 4 * ms), ch.version_ns);
    try std.testing.expectEqualStrings("zsh", ch.process.text());
    try std.testing.expectEqual(@as(?i64, null), ch.exit_code);
    try std.testing.expectEqual(@as(usize, 0), h.failures.items.len);

    // A check the window has read is closed: a part that comes late is dropped.
    h.check(3, session, block);
    h.closeCheck();
    answer(&store, h, "{\"type\":\"response\",\"id\":\"18\",\"seq\":0,\"payload\":{\"content\":\"late\"}}", 2170);
    try std.testing.expectEqual(@as(?[]u8, null), h.checking.text);

    // The ring: every call, answer, failure and event, oldest first.
    const held = h.ring.held();
    try std.testing.expectEqual(h.ring.added, held[0].len);
    try std.testing.expectEqual(Record.Kind.call, held[0][0].kind);
    try std.testing.expectEqualStrings("client.action", held[0][0].name.text());
    var events: usize = 0;
    var failures: usize = 0;
    for (held[0]) |r| switch (r.kind) {
        .event => {
            events += 1;
            try std.testing.expectEqualStrings("hosts_changed", r.name.text());
            try std.testing.expectEqual(@as(u64, 2000 * ms), r.at_ns);
        },
        .failed => failures += 1,
        else => {},
    };
    try std.testing.expectEqual(@as(usize, 1), events);
    try std.testing.expectEqual(@as(usize, 2), failures);
    const last = held[0][held[0].len - 1];
    try std.testing.expectEqual(Record{ .at_ns = 2170 * ms, .kind = .answer, .name = .of("com.superlogical.terminal.format"), .ms = 70, .bytes = last.bytes }, last);
    for (0..300) |i| h.ring.add(.{ .at_ns = i, .kind = .event });
    const wrapped = h.ring.held();
    try std.testing.expectEqual(@as(usize, 256), wrapped[0].len + wrapped[1].len);
    try std.testing.expectEqual(@as(u64, 44), wrapped[0][0].at_ns);
    try std.testing.expectEqual(@as(u64, 299), wrapped[1][wrapped[1].len - 1].at_ns);

    // A key bound to a Lua function that raised an error or ran too long
    // comes back with its session, its label and rex's message; a key
    // whose block went meanwhile, or one that was taken, doesn't.
    const typed_in = api.testId(api.SessionId, 4);
    const keyed = [_]struct { label: []const u8, reply: []const u8 }{
        .{ .label = "Ctrl+Shift+Y", .reply = "\"error\":{\"code\":\"internal\",\"message\":\"init.lua:1: boom\",\"status\":500}" },
        .{ .label = "Ctrl+B Left", .reply = "\"error\":{\"code\":\"timeout\",\"message\":\"took too long\",\"status\":504}" },
        .{ .label = "Ctrl+Shift+U", .reply = "\"error\":{\"code\":\"not_found\",\"message\":\"block not found\",\"status\":404}" },
        .{ .label = "Z", .reply = "\"payload\":{\"handled\":true}" },
    };
    for (keyed) |k| {
        try std.testing.expect(h.call("client.key", "{}", .{ .key = .of(typed_in, k.label, true) }) != null);
        try std.testing.expectEqual(@as(u32, 1), h.actions_pending);
        var buf: [256]u8 = undefined;
        answer(&store, h, try std.fmt.bufPrint(&buf, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":0,{s}}}", .{ test_store.pendingId(h, "client.key").?, k.reply }), 2200);
        try std.testing.expectEqual(@as(u32, 0), h.actions_pending);
    }
    try std.testing.expectEqual(@as(usize, 2), h.failures.items.len);
    for (h.failures.items, [_][]const u8{ "Ctrl+Shift+Y", "Ctrl+B Left" }, [_][]const u8{ "init.lua:1: boom", "took too long" }) |f, label, message| {
        try std.testing.expect(f.of.key.session.eql(typed_in));
        try std.testing.expectEqualStrings(label, f.of.key.label());
        try std.testing.expectEqualStrings(message, f.message);
    }

    // A call made for the person's act keeps its act and rex's message for
    // the window, a reply or not; a reply's owner has its outcome, and a
    // call made for no act keeps nothing.
    const split = store.open();
    const created = store.open();
    const acted = [_]struct { method: []const u8, purpose: Purpose }{
        .{ .method = "session.set_label", .purpose = .{ .act = .rename } },
        .{ .method = "session.new_split", .purpose = .{ .reply = .{ .owner = split, .act = .pane } } },
        .{ .method = "session.create", .purpose = .{ .reply = .{ .owner = created } } },
        .{ .method = "session.focus_block", .purpose = .none },
    };
    var ids: [acted.len]u64 = undefined;
    for (acted, &ids) |call, *id| {
        id.* = h.call(call.method, "{}", call.purpose).?;
        var buf: [256]u8 = undefined;
        answer(&store, h, try std.fmt.bufPrint(&buf, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":0,\"error\":{{\"code\":\"bad_request\",\"message\":\"{s} refused\",\"status\":400}}}}", .{ id.*, call.method }), 2210);
    }
    try std.testing.expectEqual(@as(usize, 4), h.failures.items.len);
    for (h.failures.items[2..], [_]failure.Act{ .rename, .pane }, [_][]const u8{ "session.set_label refused", "session.new_split refused" }) |f, act, message| {
        try std.testing.expectEqual(act, f.of.act);
        try std.testing.expectEqualStrings(message, f.message);
        try std.testing.expectEqual(control.ErrorCode.bad_request, f.code);
    }
    try std.testing.expectEqual(@as(usize, 2), h.outcomes.items.len);
    for (h.outcomes.items, [_]Owner{ split, created }, ids[1..3]) |o, owner, id| {
        try std.testing.expect(o.owner == owner and o.id == id and !o.ok());
        try std.testing.expect(std.mem.endsWith(u8, o.text(), " refused"));
    }

    // A down leaves no probe outstanding and no check waiting; what came
    // and wasn't read yet stays, and every reply still owed is lost at once,
    // telling the person of no act: rex may have run it.
    const owed = store.open();
    const owed_id = h.call("session.new_split", "{}", .{ .reply = .{ .owner = owed, .act = .pane } }).?;
    try std.testing.expect(h.call("session.close_window", "{}", .{ .act = .tab_close }) != null);
    h.sendProbe();
    h.drop();
    try std.testing.expectEqual(@as(u64, 0), h.probe.sent_ns);
    try std.testing.expect(h.checking.complete());
    try std.testing.expectEqual(@as(usize, 3), h.outcomes.items.len);
    try std.testing.expectEqual(Outcome{ .owner = owed, .id = owed_id, .result = .lost }, h.outcomes.items[2]);
    try std.testing.expectEqual(@as(usize, 4), h.failures.items.len);

    try std.testing.expect(h.call("com.superlogical.fs.drop", "{}", .none) != null);
    try std.testing.expectEqual(watch.Phase.none, mark.read().outer);

    // An owner that stops waiting: its outcomes not read go, and its calls
    // leave the table, so the pending spell times the next call and what
    // rex still answers them is dropped unread; a call made for the
    // person's act stays and still tells them of its failure.
    store.close(split);
    try std.testing.expectEqual(@as(usize, 2), h.outcomes.items.len);
    var buf_late: [256]u8 = undefined;
    const late = store.open();
    const listed = h.call("session.list", "{}", .{ .reply = .{ .owner = late } }).?;
    clock.ns = 2200 * ms;
    const moved = h.call("session.move_block", "{}", .{ .reply = .{ .owner = late, .act = .pane } }).?;
    try std.testing.expect(h.awaits("session.move_block"));
    _ = h.call("client.action", "{}", .{ .reply = .{ .owner = late } }).?;
    store.close(late);
    try std.testing.expect(!h.pending.contains(listed));
    try std.testing.expectEqual(@as(u32, 2200), mark.read().since_ms);
    try std.testing.expectEqual(@as(u32, 0), h.actions_pending);
    const answered_ns = h.answer.read().last;
    answer(&store, h, try std.fmt.bufPrint(&buf_late, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":0,\"payload\":{{}}}}", .{listed}), 2300);
    try std.testing.expectEqual(answered_ns, h.answer.read().last);
    answer(&store, h, try std.fmt.bufPrint(&buf_late, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":0,\"error\":{{\"code\":\"conflict\",\"message\":\"moved away\",\"status\":409}}}}", .{moved}), 2300);
    try std.testing.expectEqual(@as(usize, 2), h.outcomes.items.len);
    try std.testing.expectEqual(@as(usize, 5), h.failures.items.len);
    try std.testing.expectEqual(failure.Act.pane, h.failures.items[4].of.act);
    try std.testing.expectEqualStrings("moved away", h.failures.items[4].message);
    try std.testing.expect(!h.awaits("session.move_block"));
    for ([_]Owner{ created, owed }) |o| store.close(o);
    try std.testing.expectEqual(@as(usize, 0), h.outcomes.items.len);
    try std.testing.expectEqual(@as(u32, 0), store.open_owners);
}

/// A title and the process that set it (title_changed, the title method).
const Titled = struct { title: []const u8 = "", owner: ?api.Process = null };

pub const Proc = struct {
    pid: i64 = 0,
    name: []const u8 = "",
    argv0: []const u8 = "",
    script: []const u8 = "",
    cwd: []const u8 = "",

    pub fn label(self: Proc) []const u8 {
        const raw = if (self.script.len > 0) self.script else if (self.argv0.len > 0) self.argv0 else self.name;
        const bare = std.mem.trimStart(u8, raw, "-");
        return if (std.mem.lastIndexOfScalar(u8, bare, '/')) |i| bare[i + 1 ..] else bare;
    }
};

pub fn labelBefore(a: []const u8, b: []const u8) bool {
    const order = std.ascii.orderIgnoreCase(a, b);
    return if (order == .eq) std.mem.order(u8, a, b) == .lt else order == .lt;
}

fn replace(a: std.mem.Allocator, slot: *[]u8, text: []const u8) !void {
    const copy = try a.dupe(u8, text);
    a.free(slot.*);
    slot.* = copy;
}

fn setStatus(a: std.mem.Allocator, f: *Facts, id: []const u8, r: api.Record) !void {
    var held: Facts.Status = .{
        .id = &.{},
        .state = std.meta.stringToEnum(Facts.State, r.state) orelse .idle,
        .kind = std.meta.stringToEnum(Facts.Kind, r.kind) orelse .none,
        .progress = if (r.progress) |p| @intCast(std.math.clamp(p, 0, 100)) else null,
        .updated_ms = api.parseTime(r.updated_at) orelse 0,
    };
    errdefer held.deinit(a);
    inline for (.{ .{ "id", id }, .{ "app", r.app }, .{ "effective_app", r.effective_app }, .{ "title", r.title }, .{ "msg", r.msg }, .{ "owner", if (r.owner) |o| o.name else "" } }) |field| {
        @field(held, field[0]) = try a.dupe(u8, field[1]);
    }
    for (f.status.items) |*st| if (std.mem.eql(u8, st.id, id)) {
        st.deinit(a);
        st.* = held;
        return;
    };
    try f.status.append(a, held);
}

fn removeStatus(a: std.mem.Allocator, f: *Facts, id: []const u8) void {
    for (f.status.items, 0..) |st, i| if (std.mem.eql(u8, st.id, id)) {
        st.deinit(a);
        _ = f.status.orderedRemove(i);
        return;
    };
}

const testing = std.testing;
const test_store = @import("test_store.zig");

test "a process label takes argv0, then name, without a login dash" {
    try testing.expectEqualStrings("zsh", (Proc{ .name = "zsh", .argv0 = "-zsh" }).label());
    try testing.expectEqualStrings("ssh", (Proc{ .name = "ssh" }).label());
}

test "a host comes up with session.bootstrap's answer, keeps the server's clients, and a session's view from before until it is settled, holds its plugins and reads them again when they change, never an older set, asks tunnel.info again when a tunnel's owner changes, asks rex nothing of a session it leaves, fetches a dropped event's state again, relays an action's call to the server it names and replies with its outcome, refuses one it can't make or that restarts a plugin, and keeps its sessions across a down until the next bootstrap, where a Retry or a wake clears failed and a down from before the Retry can't set it again, sends the recorded shortcuts as a layer worked out from its own keymap and fetches it again when they change, and keeps the keymap's or hosts list's hash or a session's label it can't copy whole, and a session's renamed label when a view answered at an older seq says the old one, and a block's owner change nom can't read is an error that still asks the list" {
    var failing = std.testing.FailingAllocator.init(testing.allocator, .{});
    var store = Store.init(failing.allocator(), .{ .func = @import("../rex/test_data.zig").noWake });
    defer store.deinit();
    const h = try store.addHost("box", "", &test_store.nowhere, .{});
    // The own host has no key until its up names its host_id.
    try testing.expect(h.key == null);
    // Up as far as sending goes: requests queue in the outbox, and nothing
    // dials them.
    h.link.up_gen = 1;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = api.testId(api.SessionId, 1);
    const tunnel = api.testId(api.BlockId, 21);
    const nine = api.testId(api.ClientId, 9);
    const ten = api.testId(api.ClientId, 10);
    const eleven = api.testId(api.ClientId, 11);

    const shown = api.testId(api.BlockId, 22);
    test_store.upWith(&store, h, .{ .gen = 1, .body = try std.fmt.allocPrint(a,
        \\{{"client_id":"{f}","server_status":{{"host_id":"h","instance_id":"i1","started_at":"2026-10-03T12:00:00Z","exit_empty":true,"plugins_generation":2,"plugins":[{{"name":"clock","pid":42}}]}},"attach_all":{{"sessions":[{{"session_id":"{f}","label":"work"}}]}},
        \\"attached_sessions":[{{"session":{{"session_id":"{f}","label":"work"}},"view":{{"revision":3,"session_id":"{f}","label":"work","windows":[]}}}}],
        \\"data_tickets":[{{"session_id":"{f}","block_id":"{f}","data_ref_id":"terminal","ticket":"AAAAAAAAAAAAAAAAAAAAAA","expires_in_ms":60000}}]}}
    , .{ ten, s, s, s, s, shown }) });
    try testing.expect(h.synced and h.attached.?.eql(s) and h.joined.?.eql(s) and h.view(s).?.revision == 3 and std.mem.eql(*Host, store.ups.items, &.{h}));
    try testing.expectEqualStrings("h", store.keyText(h.key.?));
    try testing.expectEqual(@as(?[16]u8, @splat(0)), h.takeReady(shown));
    try testing.expectEqual(@as(?[16]u8, null), h.takeReady(shown));
    // The server's status is kept, and its version asked once for the process.
    try testing.expectEqualStrings("i1", h.instance.id);
    try testing.expectEqual(@as(?i64, 1791028800000), h.instance.started_ms);
    try testing.expect(h.instance.exit_empty and !h.instance.warned);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "server.version"));
    try testing.expectEqualStrings("clock", h.pluginList()[0].name);
    try testing.expectEqual(@as(usize, 0), test_store.queued(h, "server.status"));
    try store.event(h, "plugins_changed", "{\"generation\":4}", 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "server.status"));
    answer(&store, h, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":2,\"payload\":{{\"plugins_generation\":4,\"plugins\":[{{\"name\":\"weather\"}}]}}}}", .{test_store.pendingId(h, "server.status").?}), 0);
    try testing.expectEqualStrings("weather", h.pluginList()[0].name);
    try store.answered(h, 0, .plugins, "{\"plugins_generation\":3,\"plugins\":[]}", a, 0, 0);
    try testing.expectEqual(@as(usize, 1), h.pluginList().len);
    answer(&store, h, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":2,\"payload\":{{\"rex_version\":\"1.2.0\"}}}}", .{test_store.pendingId(h, "server.version").?}), 0);
    try testing.expect(std.mem.indexOf(u8, h.instance.version, "1.2.0") != null);
    try store.answered(h, 0, .creators, "{\"creators\":[{\"name\":\"com.superlogical.fs\",\"title\":\"Files\"}]}", a, 0, 0);
    try testing.expectEqualStrings("Files", h.creatorTitle(a, "com.superlogical.fs"));
    try store.event(h, "block_creators_changed", "{\"generation\":2}", 1, a);
    try testing.expectEqual(@as(usize, 2), test_store.queued(h, "block_creator.list"));
    inline for (.{ .{ "client.list", 1 }, .{ "session.list_blocks", 1 }, .{ "session.view", 0 }, .{ "session.attach", 0 }, .{ "client.keymap", 1 }, .{ "hosts.list", 1 } }) |want| try testing.expectEqual(@as(usize, want[1]), test_store.queued(h, want[0]));
    // A view change the held view already has still asks the list: it marks
    // the ask still out, whose answer, or failure, asks again.
    const changed = try std.fmt.allocPrint(a, "{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"session_view_changed\",\"payload\":{{\"revision\":3}}}}}}", .{s});
    try store.event(h, "session_event", changed, 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "session.list_blocks"));
    answer(&store, h, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":3,\"payload\":{{\"blocks\":[]}}}}", .{test_store.pendingId(h, "session.list_blocks").?}), 0);
    try testing.expectEqual(@as(usize, 2), test_store.queued(h, "session.list_blocks"));
    try store.event(h, "session_event", changed, 1, a);
    answer(&store, h, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":3,\"error\":{{\"code\":\"internal\",\"message\":\"x\",\"status\":500}}}}", .{test_store.pendingId(h, "session.list_blocks").?}), 0);
    try testing.expectEqual(@as(usize, 3), test_store.queued(h, "session.list_blocks"));
    // Recorded shortcuts: a host that is up asks again, first without them, and is sent the layer its own keymap's keys make.
    store.setRecorded(&.{.{ .action = "client.tab.new", .key = "ctrl+alt+j" }});
    try testing.expectEqual(@as(usize, 2), test_store.queued(h, "client.keymap"));
    try testing.expectEqual(@as(usize, 0), test_store.sentWith(h, "\"overrides\""));
    try store.answered(h, 0, .keymap_beneath, "{\"bindings\":[{\"keys\":[\"ctrl+shift+t\"],\"action\":\"client.tab.new\",\"source\":\"nom-defaults\"}]}", a, 0, 0);
    try testing.expectEqual(@as(usize, 3), test_store.queued(h, "client.keymap"));
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "\"overrides\":[{\"name\":\"shortcuts\",\"bindings\":[{\"keys\":[\"ctrl+alt+j\"],\"action\":\"client.tab.new\"}],\"removals\":[{\"keys\":[\"ctrl+shift+t\"],\"action\":\"client.tab.new\"}]}]"));
    // A host that doesn't bind that key is sent no removal of it.
    try store.answered(h, 0, .keymap_beneath, "{\"bindings\":[]}", a, 0, 0);
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "\"removals\":[]}]"));
    store.recorded = &.{};
    // A keymap, hosts list or label that can't be copied whole leaves the
    // hash or label held, freed once with the host, so the next
    // keymap_changed or hosts_changed naming another hash asks again.
    try store.answered(h, 0, .keymap, "{\"config\":{\"hash\":\"k1\"}}", a, 0, 0);
    try store.answered(h, 0, .hosts_list, "{\"hash\":\"h1\"}", a, 0, 0);
    for (0..2) |copied| {
        failing.fail_index = failing.alloc_index + copied;
        try testing.expectError(error.OutOfMemory, store.answered(h, 0, .keymap, "{\"config\":{\"hash\":\"k2\"}}", a, 0, 0));
        try testing.expectEqualStrings("k1", h.keymap_hash);
    }
    for (0..2) |copied| {
        failing.fail_index = failing.alloc_index + copied;
        try testing.expectError(error.OutOfMemory, store.answered(h, 0, .hosts_list, "{\"hash\":\"h2\"}", a, 0, 0));
        try testing.expectEqualStrings("h1", h.hosts_hash);
    }
    failing.fail_index = failing.alloc_index;
    try testing.expectError(error.OutOfMemory, store.event(h, "session_event", try std.fmt.allocPrint(a, "{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"session_label_changed\",\"payload\":{{\"label\":\"play\"}}}}}}", .{s}), 1, a));
    try testing.expectEqualStrings("work", h.sessions.items[0].label);
    failing.fail_index = std.math.maxInt(usize);
    const unanswered = test_store.queued(h, "client.keymap");
    try store.event(h, "keymap_changed", "{\"generation\":3,\"hash\":\"k1\"}", 1, a);
    try testing.expectEqual(unanswered + 1, test_store.queued(h, "client.keymap"));
    while (test_store.pendingId(h, "client.keymap")) |id| answer(&store, h, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":3,\"payload\":{{\"config\":{{\"hash\":\"k1\"}}}}}}", .{id}), 0);
    const settled = test_store.queued(h, "client.keymap");
    try store.event(h, "keymap_changed", "{\"generation\":3,\"hash\":\"k1\"}", 1, a);
    try testing.expectEqual(settled, test_store.queued(h, "client.keymap"));
    try store.event(h, "keymap_changed", "{\"generation\":3,\"hash\":\"k2\"}", 1, a);
    try testing.expectEqual(settled + 1, test_store.queued(h, "client.keymap"));
    try store.event(h, "session_event", try std.fmt.allocPrint(a, "{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"session_label_changed\",\"payload\":{{\"label\":\"play\"}}}}}}", .{s}), 5, a);
    try testing.expectEqualStrings("play", h.sessions.items[0].label);
    try store.answered(h, 0, .{ .view = s }, try std.fmt.allocPrint(a, "{{\"revision\":3,\"session_id\":\"{f}\",\"label\":\"work\",\"windows\":[]}}", .{s}), a, 0, 3);
    try testing.expectEqualStrings("play", h.sessions.items[0].label);
    try testing.expect(!h.clients_known);
    try store.answered(h, 0, .client_list, try std.fmt.allocPrint(a, "{{\"clients\":[{{\"client_id\":\"{f}\",\"info\":{{\"label\":\"studio\"}},\"principal\":{{\"kind\":\"peer\"}}}},{{\"client_id\":\"{f}\"}}]}}", .{ nine, ten }), a, 0, 0);
    try testing.expect(h.clients_known and h.clients.contains(nine) and h.clients.contains(ten));
    try testing.expectEqualStrings("studio", h.clients.get(nine).?);
    try store.event(h, "client_joined", try std.fmt.allocPrint(a, "{{\"client\":{{\"client_id\":\"{f}\",\"info\":{{\"label\":\"here\"}}}}}}", .{eleven}), 1, a);
    try testing.expectEqualStrings("here", h.clients.get(eleven).?);
    try store.event(h, "client_changed", try std.fmt.allocPrint(a, "{{\"client\":{{\"client_id\":\"{f}\",\"info\":{{\"label\":\"there\"}}}}}}", .{eleven}), 1, a);
    try testing.expectEqualStrings("there", h.clients.get(eleven).?);
    try store.event(h, "client_left", try std.fmt.allocPrint(a, "{{\"client_id\":\"{f}\"}}", .{nine}), 1, a);
    try testing.expect(!h.clients.contains(nine) and h.clients.contains(ten) and h.clients.contains(eleven));

    const owned_by_ten = try std.fmt.allocPrint(a, "{{\"blocks\":[{{\"block_id\":\"{f}\",\"creator_name\":\"{s}\",\"owner\":\"{f}\"}}]}}", .{ tunnel, api.tunnel_creator, ten });
    try store.answered(h, 0, .{ .list_blocks = .{ .session = s } }, owned_by_ten, a, 0, 0);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "com.superlogical.tunnel.info"));
    try store.answered(h, 0, .{ .fact = .{ .block = tunnel, .kind = .tunnel } }, try std.fmt.allocPrint(a, "{{\"flavor\":\"dial\",\"client_address\":\"127.0.0.1:41183\",\"last_owner\":\"{f}\",\"connections\":0}}", .{ten}), a, 0, 0);
    try testing.expectEqualStrings("127.0.0.1:41183", h.factsOf(tunnel).?.tunnel.?.client_address);
    // The same owner asks nothing; its owner's drop asks again.
    try store.answered(h, 0, .{ .list_blocks = .{ .session = s } }, owned_by_ten, a, 0, 0);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "com.superlogical.tunnel.info"));
    try store.answered(h, 0, .{ .list_blocks = .{ .session = s } }, try std.fmt.allocPrint(a, "{{\"blocks\":[{{\"block_id\":\"{f}\",\"creator_name\":\"{s}\"}}]}}", .{ tunnel, api.tunnel_creator }), a, 0, 0);
    try testing.expectEqual(@as(usize, 2), test_store.queued(h, "com.superlogical.tunnel.info"));
    try testing.expect(!(h.asking(.list_blocks, s) orelse return error.TestNotOut).value_ptr.purpose.list_blocks.again);
    try testing.expectError(error.MissingField, store.event(h, "session_event", try std.fmt.allocPrint(a, "{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"block_owner_changed\",\"payload\":{{\"owner\":\"{f}\"}}}}}}", .{ s, ten }), 1, a));
    try testing.expect((h.asking(.list_blocks, s) orelse return error.TestNotOut).value_ptr.purpose.list_blocks.again);

    // Leaving asks rex nothing: nom stays attached and keeps its claims, as
    // Rex.app does when it shows another session.
    h.attach(s);
    h.leave();
    try testing.expectEqual(@as(usize, 0), test_store.queued(h, "session.disown_block"));
    try testing.expectEqual(@as(usize, 0), test_store.queued(h, "session.detach"));
    h.attach(s);
    try testing.expect(h.attached.?.eql(s) and h.joined == null);

    // A dropped event is fetched again; one about the server's sessions
    // asks for the list.
    try store.event(h, "event_dropped", "{\"event_type\":\"session_created\",\"size\":9000000}", 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "session.list"));
    try testing.expectEqual(@as(usize, 0), h.raised.items.len);

    inline for (.{
        .{ "session_destroyed", true, false, Refetch{ .sessions = true } },
        .{ "session_moved", false, false, Refetch{ .sessions = true } },
        .{ "session_view_changed", true, false, Refetch{ .session = true } },
        .{ "block_event", true, true, Refetch{ .session = true, .block = true } },
        .{ "hosts_changed", false, false, Refetch{ .hosts = true } },
        .{ "keymap_changed", false, false, Refetch{ .keymap = true } },
        .{ "client_call_requested", false, false, Refetch{} },
        .{ "tailscale_status_changed", false, false, Refetch{} },
    }) |row| try testing.expectEqual(row[3], refetch(row[0], row[1], row[2]));
    try store.event(h, "event_dropped", try std.fmt.allocPrint(a, "{{\"event_type\":\"block_event\",\"session_id\":\"{f}\",\"block_id\":\"{f}\",\"creator_name\":\"{s}\",\"size\":2000000}}", .{ s, tunnel, api.tunnel_creator }), 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "session.view"));
    try testing.expectEqual(@as(usize, 3), test_store.queued(h, "com.superlogical.tunnel.info"));
    // A view answer nom can't read leaves no call out, so the next view
    // change asks again.
    answer(&store, h, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":9,\"payload\":{{}}}}", .{test_store.pendingId(h, "session.view").?}), 0);
    try store.event(h, "session_event", try std.fmt.allocPrint(a, "{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"session_view_changed\",\"payload\":{{\"revision\":4}}}}}}", .{s}), 1, a);
    try testing.expectEqual(@as(usize, 2), test_store.queued(h, "session.view"));

    const browser = api.testId(api.BlockId, 23);
    try store.answered(h, 0, .{ .list_blocks = .{ .session = s } }, try std.fmt.allocPrint(a, "{{\"blocks\":[{{\"block_id\":\"{f}\",\"creator_name\":\"{s}\"}},{{\"block_id\":\"{f}\",\"creator_name\":\"com.superlogical.fs\",\"ui\":[\"terminal\"]}}]}}", .{ tunnel, api.tunnel_creator, browser }), a, 0, 0);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "com.superlogical.fs.title"));
    try testing.expectEqual(@as(usize, 0), test_store.queued(h, "com.superlogical.terminal.title"));
    try testing.expect(!h.hasTerminalCreator(s, browser));
    try store.event(h, "event_dropped", try std.fmt.allocPrint(a, "{{\"event_type\":\"block_event\",\"session_id\":\"{f}\",\"block_id\":\"{f}\",\"creator_name\":\"com.superlogical.fs\",\"size\":2000000}}", .{ s, browser }), 1, a);
    try testing.expectEqual(@as(usize, 2), test_store.queued(h, "com.superlogical.fs.title"));

    const closing = api.testId(api.BlockId, 24);
    const others = try std.fmt.allocPrint(a, "{{\"block_id\":\"{f}\",\"creator_name\":\"{s}\"}},{{\"block_id\":\"{f}\",\"creator_name\":\"com.superlogical.fs\",\"ui\":[\"terminal\"]}}", .{ tunnel, api.tunnel_creator, browser });
    const terminal = try std.fmt.allocPrint(a, "{{\"block_id\":\"{f}\",\"creator_name\":\"{s}\"}}", .{ closing, api.terminal_creator });
    const listed_without = try std.fmt.allocPrint(a, "{{\"blocks\":[{s}]}}", .{others});
    const listed_with = try std.fmt.allocPrint(a, "{{\"blocks\":[{s},{s}]}}", .{ others, terminal });
    const block_closed = try std.fmt.allocPrint(a, "{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"block_closed\",\"payload\":{{\"block_id\":\"{f}\",\"reason\":\"request\"}}}}}}", .{ s, closing });
    for ([_]bool{ true, false }, 0..) |view_first, n| {
        errdefer std.debug.print("a closed block, the view answered first {}\n", .{view_first});
        const view_with = try std.fmt.allocPrint(a, "{{\"revision\":{d},\"session_id\":\"{f}\",\"windows\":[{{\"window_id\":\"{f}\",\"layers\":[{{\"kind\":\"tiled\",\"blocks\":[{s}]}}]}}]}}", .{ 5 + 2 * n, s, api.testId(api.WindowId, 1), terminal });
        const view_without = try std.fmt.allocPrint(a, "{{\"revision\":{d},\"session_id\":\"{f}\",\"windows\":[]}}", .{ 6 + 2 * n, s });
        try store.answered(h, 0, .{ .view = s }, view_with, a, 0, 0);
        try store.answered(h, 0, .{ .list_blocks = .{ .session = s } }, listed_with, a, 0, 0);
        try store.event(h, "session_event", block_closed, 1, a);
        try testing.expect(h.factsOf(closing) != null);
        for ([_]bool{ view_first, !view_first }, [_]bool{ true, false }) |of_view, still_held| {
            if (of_view) {
                try store.answered(h, 0, .{ .view = s }, view_without, a, 0, 0);
            } else {
                try store.answered(h, 0, .{ .list_blocks = .{ .session = s } }, listed_without, a, 0, 0);
            }
            try testing.expectEqual(still_held, h.factsOf(closing) != null);
        }
    }

    const far = try store.addHost("far", "far-id", &test_store.nowhere, .{});
    const twin = try store.addHost("far", "twin-id", &test_store.nowhere, .{});
    _ = try store.addHost("away", "away-id", &test_store.nowhere, .{});
    for ([_]*Host{ far, twin }) |up| {
        up.link.up_gen = 1;
        up.conn = .up;
    }
    const bare = try store.addHost("bare", "", &test_store.nowhere, .{});
    store.apply(bare, .{ .up = .{ .gen = 1, .try_index = 0, .client_id = @constCast(""), .host_id = @constCast(""), .api_revision = control.api_revision } });
    const run = bare.key.?;
    try testing.expect(bare.isUp() and store.keptText(run) == null and store.keptText(h.key.?) != null);
    try testing.expect(try store.keyOf(store.keyText(run)) == null and store.knownKey(store.keyText(run)) == run);
    try testing.expectEqualDeep(@as([]const Server, &.{ .{ .name = "far", .id = "far-id" }, .{ .name = "bare", .id = store.keyText(run) } }), try store.servers(a, h));
    store.apply(bare, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0 } });
    store.apply(bare, .{ .up = .{ .gen = 2, .try_index = 0, .client_id = @constCast(""), .host_id = @constCast(""), .api_revision = control.api_revision } });
    try testing.expectEqual(run, bare.key.?);
    try testing.expectEqualDeep(@as([]const Server, &.{ .{ .name = "box", .id = "h" }, .{ .name = "far", .id = "twin-id" }, .{ .name = "bare", .id = store.keyText(run) } }), try store.servers(a, far));

    try store.event(h, "client_call_requested", "{\"call_id\":\"c0\",\"server\":\"far-id\",\"method\":\"server.version\"}", 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "{\"call_id\":\"c0\",\"error\":{\"code\":\"refused\",\"message\":\"no action this client started is running\"}}"));
    try testing.expectEqual(@as(usize, 0), test_store.queued(far, "server.version"));

    try testing.expect(h.call("client.action", "{\"action\":\"mylayout\"}", .none) != null);
    try store.event(h, "client_call_requested", "{\"call_id\":\"c1\",\"server\":\"far-id\",\"method\":\"session.set_label\",\"args\":{\"label\":\"x\"}}", 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(far, "\"method\":\"session.set_label\",\"payload\":{\"label\":\"x\"}"));
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "client.reply"));
    answer(&store, far, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":2,\"payload\":{{\"label\":\"x\"}}}}", .{test_store.pendingId(far, "session.set_label").?}), 0);
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "{\"call_id\":\"c1\",\"result\":{\"label\":\"x\"}}"));
    try store.event(h, "client_call_requested", "{\"call_id\":\"p1\",\"server\":\"far-id\",\"method\":\"server.plugin_restart\",\"args\":{\"name\":\"clock\"}}", 1, a);
    try testing.expectEqual(@as(usize, 0), test_store.queued(far, "server.plugin_restart"));
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "{\"call_id\":\"p1\",\"error\":{\"code\":\"refused\",\"message\":\"only a person restarts a plugin\"}}"));
    try store.event(h, "client_call_requested", "{\"call_id\":\"c2\",\"server\":\"far-id\",\"method\":\"server.version\"}", 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(far, "\"method\":\"server.version\",\"payload\":{}"));
    answer(&store, far, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":3,\"error\":{{\"code\":\"no_such_code\",\"message\":\"it broke\",\"status\":500}}}}", .{test_store.pendingId(far, "server.version").?}), 0);
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "{\"call_id\":\"c2\",\"error\":{\"code\":\"no_such_code\",\"message\":\"it broke\"}}"));
    try store.event(h, "client_call_requested", "{\"call_id\":\"c3\",\"server\":\"nowhere-id\",\"method\":\"server.version\"}", 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "{\"call_id\":\"c3\",\"error\":{\"code\":\"not_found\",\"message\":\"no server nowhere-id\"}}"));
    try store.event(h, "client_call_requested", "{\"call_id\":\"c4\",\"server\":\"away-id\",\"method\":\"server.version\"}", 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "{\"call_id\":\"c4\",\"error\":{\"code\":\"conflict\",\"message\":\"away is not connected\"}}"));
    try store.event(h, "client_call_requested", "{\"call_id\":\"c5\",\"server\":\"far-id\",\"method\":\"server.version\"}", 1, a);
    store.apply(far, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0 } });
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(h, "{\"call_id\":\"c5\",\"error\":{\"code\":\"conflict\",\"message\":\"far is not connected\"}}"));
    // A call still out when the asking connection goes is answered nowhere:
    // the next connection never asked it.
    try store.event(h, "client_call_requested", "{\"call_id\":\"c6\",\"server\":\"twin-id\",\"method\":\"server.version\"}", 1, a);
    try testing.expectEqual(@as(usize, 1), test_store.queued(twin, "server.version"));
    const replies = test_store.queued(h, "client.reply");

    // A down keeps the sessions listed until the next bootstrap.
    store.apply(h, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0, .failed = true } });
    store.dirty = false;
    var wakes: usize = 0;
    store.wake = .{ .ctx = &wakes, .func = test_store.countWake };
    store.retry(h);
    try testing.expect(!h.conn.down.failed);
    try testing.expect(store.dirty);
    try testing.expectEqual(@as(usize, 1), wakes);
    store.apply(h, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0, .failed = true } });
    try testing.expect(!h.conn.down.failed);
    store.apply(h, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0, .failed = true, .retried = 1 } });
    try testing.expect(h.conn.down.failed);
    store.woke();
    try testing.expect(!h.conn.down.failed);
    store.apply(h, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0 } });
    try testing.expectEqual(@as(usize, 1), h.sessions.items.len);
    try testing.expect(h.listed.get(s) != null);
    // The next bootstrap attaches the session shown when the link went.
    const wanted = h.link.line.shared.lock().want;
    h.link.line.shared.unlock();
    try testing.expect(wanted.?.eql(s));

    // A resumed client is still attached where it was, and stays so: shown
    // elsewhere now, it asks rex nothing of that session.
    const other = api.testId(api.SessionId, 2);
    test_store.upWith(&store, h, .{ .gen = 2, .resumed = true, .body = try std.fmt.allocPrint(a,
        \\{{"server_status":{{"instance_id":"i1","started_at":"2026-10-03T12:00:00Z","exit_empty":true}},"attach_all":{{"sessions":[{{"session_id":"{f}","label":"work"}},{{"session_id":"{f}","label":"play"}}]}},
        \\"attached_sessions":[{{"session":{{"session_id":"{f}","label":"play"}},"view":{{"revision":1,"session_id":"{f}","windows":[]}}}}]}}
    , .{ s, other, other, other }) });
    try testing.expect(h.attached.?.eql(other) and h.view(s) != null);
    try testing.expectEqual(@as(usize, 0), h.pluginList().len);
    // The same process asks nothing again, and keeps what it knew of it.
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "server.version"));
    try testing.expect(h.instance.version.len > 0);
    try testing.expectEqual(@as(usize, 0), test_store.queued(h, "session.disown_block"));
    answer(&store, twin, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":2,\"payload\":{{}}}}", .{test_store.pendingId(twin, "server.version").?}), 0);
    try testing.expectEqual(replies, test_store.queued(h, "client.reply"));
    try testing.expectEqual(@as(usize, 3), test_store.queued(h, "session.view"));

    // A new client after a down: a session no longer listed goes, with its
    // view, its listed blocks and their facts.
    store.apply(h, .{ .down = .{ .reason = .host_closed, .since_wall_ms = 0 } });
    try testing.expect(h.factsOf(tunnel) != null);
    test_store.upWith(&store, h, .{ .gen = 3, .body = try std.fmt.allocPrint(a, "{{\"server_status\":{{\"instance_id\":\"i2\",\"started_at\":\"2026-10-04T12:00:00Z\"}},\"attach_all\":{{\"sessions\":[{{\"session_id\":\"{f}\",\"label\":\"play\"}}]}},\"attached_sessions\":[]}}", .{other}) });
    // A restarted server is a new process: its version is asked again.
    try testing.expectEqualStrings("i2", h.instance.id);
    try testing.expect(!h.instance.exit_empty and h.instance.version.len == 0);
    try testing.expectEqual(@as(usize, 2), test_store.queued(h, "server.version"));
    try testing.expect(h.session(s) == null and h.view(s) == null and h.listed.get(s) == null and h.factsOf(tunnel) == null);
    try testing.expectEqual(@as(usize, 1), h.sessions.items.len);

    // Refresh Sessions reads the list again: a new session comes, and every
    // session's view and blocks are fetched, a kept one's too; then one no
    // longer listed goes.
    const fresh = api.testId(api.SessionId, 3);
    h.refresh();
    try testing.expectEqual(@as(usize, 2), test_store.queued(h, "session.list"));
    const blocks_before = test_store.queued(h, "session.list_blocks");
    const views_before = test_store.queued(h, "session.view");
    try store.answered(h, 0, .refresh, try std.fmt.allocPrint(a, "{{\"sessions\":[{{\"session_id\":\"{f}\",\"label\":\"play\"}},{{\"session_id\":\"{f}\",\"label\":\"new\"}}]}}", .{ other, fresh }), a, 0, 0);
    try testing.expectEqual(views_before + 1, test_store.queued(h, "session.view"));
    // The kept session's list, still out from the bootstrap, is asked again
    // once it answers.
    try testing.expectEqual(blocks_before + 1, test_store.queued(h, "session.list_blocks"));
    const out = (h.asking(.list_blocks, other) orelse return error.TestNotOut).key_ptr.*;
    answer(&store, h, try std.fmt.allocPrint(a, "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":4,\"payload\":{{\"blocks\":[]}}}}", .{out}), 0);
    try testing.expectEqual(blocks_before + 2, test_store.queued(h, "session.list_blocks"));
    try store.answered(h, 0, .{ .view = other }, try std.fmt.allocPrint(a, "{{\"revision\":2,\"session_id\":\"{f}\",\"windows\":[{{\"window_id\":\"{f}\",\"layers\":[{{\"kind\":\"tiled\",\"blocks\":[{s}]}}]}}]}}", .{ other, api.testId(api.WindowId, 1), terminal }), a, 0, 0);
    try testing.expect(h.factsOf(closing) != null);
    try store.answered(h, 0, .refresh, try std.fmt.allocPrint(a, "{{\"sessions\":[{{\"session_id\":\"{f}\",\"label\":\"new\"}}]}}", .{fresh}), a, 0, 0);
    try testing.expect(h.session(other) == null and h.session(fresh) != null);
    try testing.expect(h.factsOf(closing) == null);

    for ([_]?u64{ null, 1, 1, 3, 3 }, 1..) |before, revision| {
        try store.answered(h, 0, .{ .view = fresh }, try std.fmt.allocPrint(a, "{{\"revision\":{d},\"session_id\":\"{f}\",\"windows\":[]}}", .{ revision, fresh }), a, 0, 0);
        const held = h.views.get(fresh).?.held.?;
        try testing.expectEqual(before, if (held.before) |b| b.view.revision else null);
        if (revision == 3) held.settle(store.alloc);
    }
}

test "a block keeps each program status record whole, its OSC 9;4 progress, its title's owner, its foreground process's argv0 and, asked only of a terminal, its ports from the answer and ports_changed, which is still raised, the newer of the two, until a down; a host keeps its first up and its listed icon, one added from the window is known until rex stops listing it, and asks its link for a ping when a pane's stream drops only while it is up" {
    var store = Store.init(testing.allocator, .{ .func = @import("../rex/test_data.zig").noWake });
    defer store.deinit();
    const h = try store.addHost("box", "", &test_store.nowhere, .{});
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = api.testId(api.SessionId, 1);
    const b = api.testId(api.BlockId, 1);
    const early = api.testId(api.BlockId, 3);
    try h.facts.put(testing.allocator, b, .{});
    try h.facts.put(testing.allocator, early, .{});
    const f = h.facts.getPtr(b).?;
    const ev = struct {
        fn send(st: *Store, host: *Host, sid: api.SessionId, block: api.BlockId, seq: u64, name: []const u8, json: []const u8, mem: std.mem.Allocator) !void {
            try st.blockEvent(host, sid, .{ .block_id = block, .name = name, .payload = try std.json.parseFromSliceLeaky(std.json.Value, mem, json, .{}) }, seq, mem);
        }
    };

    // Events ahead of a block's answer wait for it, as the answer is the
    // baseline (rex's API reference, "Combining Results With Events"): one at or
    // below its seq is in it, one above applies on top and is listed as a
    // move, and OSC 9;4, in no answer, applies whatever its seq.
    try ev.send(&store, h, s, early, 1, "progress_report", "{\"state\":\"set\"}", a);
    try ev.send(&store, h, s, early, 2, "program_status_changed", "{\"id\":\"\",\"record\":{\"state\":\"done\"}}", a);
    try ev.send(&store, h, s, early, 4, "program_status_changed", "{\"id\":\"lint\",\"record\":{\"state\":\"error\"}}", a);
    try testing.expectEqual(@as(usize, 0), h.facts.getPtr(early).?.status.items.len);
    try store.answered(h, 0, .{ .fact = .{ .block = early, .kind = .program_status } }, "{\"records\":[{\"state\":\"working\"}]}", a, 0, 3);
    const e = h.facts.getPtr(early).?;
    try testing.expectEqual(Facts.State.working, e.status.items[0].state);
    try testing.expectEqualStrings("lint", e.status.items[1].id);
    try testing.expectEqual(@as(?Facts.Osc94, .{ .state = .set }), e.osc94);
    try testing.expectEqualSlices(Move, &.{.{ .host = h, .block = early, .before = .working, .now = .@"error" }}, store.moves.items);

    // The answer: root first, every field kept; an unknown state reads as
    // idle, an unknown kind as none, a progress past 100 as 100, and a bad
    // time as 0.
    try testing.expect(!f.status_known);
    try store.answered(h, 0, .{ .fact = .{ .block = b, .kind = .program_status } },
        \\{"records":[{"state":"blocked","kind":"permission","progress":70,"app":"claude","effective_app":"claude","title":"Fix the build","msg":"Allow edit?","updated_at":"2026-10-03T12:00:00Z","owner":{"pid":4,"name":"node"}},
        \\{"id":"build","state":"sleeping","kind":"telepathy","progress":250,"effective_app":"claude","updated_at":"yesterday"}]}
    , a, 0, 0);
    try testing.expect(f.status_known);
    try testing.expectEqual(@as(usize, 2), f.status.items.len);
    const root = f.status.items[0];
    try testing.expectEqualStrings("", root.id);
    try testing.expectEqual(Facts.State.blocked, root.state);
    try testing.expectEqual(Facts.Kind.permission, root.kind);
    try testing.expectEqual(@as(?u7, 70), root.progress);
    inline for (.{ .{ "claude", "app" }, .{ "claude", "effective_app" }, .{ "Fix the build", "title" }, .{ "Allow edit?", "msg" }, .{ "node", "owner" } }) |want| try testing.expectEqualStrings(want[0], @field(root, want[1]));
    try testing.expectEqual(@as(i64, 1791028800000), root.updated_ms);
    const child = f.status.items[1];
    try testing.expectEqualStrings("build", child.id);
    try testing.expect(child.state == .idle and child.kind == .none and child.progress.? == 100 and child.updated_ms == 0);
    // A failed answer: no answer is coming, so what events say is known,
    // those that waited for it among them.
    const quiet = api.testId(api.BlockId, 2);
    try h.facts.put(testing.allocator, quiet, .{});
    try ev.send(&store, h, s, quiet, 1, "program_status_changed", "{\"id\":\"\",\"record\":{\"state\":\"done\"}}", a);
    store.failed(h, 0, .{ .purpose = .{ .fact = .{ .block = quiet, .kind = .program_status } }, .sent_ns = 0, .method = .of("terminal.program_status"), .counted = false }, .{ .code = .not_found, .code_text = "not_found", .message = "", .status = 404 }, 0);
    try testing.expect(h.facts.getPtr(quiet).?.status_known);
    try testing.expectEqual(Facts.State.done, status.summary(h.facts.getPtr(quiet).?));

    // A report replaces its record whole: what it leaves out goes. Each is
    // compared on its own, so the same report again, after the answer and
    // before anything looked, moves nothing.
    store.dirty = false;
    store.moves.clearRetainingCapacity();
    for ([_]u64{ 5, 6 }) |seq| try ev.send(&store, h, s, b, seq, "program_status_changed",
        \\{"id":"","record":{"state":"done","app":"claude","updated_at":"2026-10-03T12:00:30.25Z"},"reason":"report"}
    , a);
    try testing.expect(store.dirty);
    try testing.expectEqualSlices(Move, &.{.{ .host = h, .block = b, .before = .blocked, .now = .done }}, store.moves.items);
    try testing.expectEqual(Facts.State.done, f.status.items[0].state);
    try testing.expect(f.status.items[0].kind == .none and f.status.items[0].progress == null);
    try testing.expectEqualStrings("", f.status.items[0].msg);
    try testing.expectEqualStrings("", f.status.items[0].owner);
    try testing.expectEqual(@as(i64, 1791028830250), f.status.items[0].updated_ms);

    store.dirty = false;
    try ev.send(&store, h, s, b, 7, "progress_report", "{\"state\":\"set\",\"progress\":40}", a);
    try testing.expect(store.dirty);
    try testing.expectEqual(Facts.Osc94{ .state = .set, .progress = 40 }, f.osc94.?);
    try ev.send(&store, h, s, b, 7, "progress_report", "{\"state\":\"indeterminate\"}", a);
    try testing.expectEqual(Facts.Osc94{ .state = .indeterminate }, f.osc94.?);
    try ev.send(&store, h, s, b, 7, "progress_report", "{\"state\":\"remove\"}", a);
    try testing.expectEqual(@as(?Facts.Osc94, null), f.osc94);

    try ev.send(&store, h, s, b, 7, "title_changed", "{\"title\":\"notes.md\",\"owner\":{\"pid\":5,\"name\":\"nvim\"}}", a);
    try testing.expectEqualStrings("nvim", f.title_owner);
    try ev.send(&store, h, s, b, 7, "title_changed", "{\"title\":\"~/src\"}", a);
    try testing.expectEqualStrings("", f.title_owner);
    try store.answered(h, 0, .{ .fact = .{ .block = b, .kind = .title } }, "{\"title\":\"~/src\",\"owner\":{\"pid\":6,\"name\":\"zsh\"}}", a, 0, 0);
    try testing.expectEqualStrings("zsh", f.title_owner);

    try ev.send(&store, h, s, b, 7, "process_changed", "{\"foreground\":{\"pid\":7,\"user_id\":0,\"name\":\"node\",\"argv0\":\"pi\"}}", a);
    try testing.expectEqualStrings("pi", f.argv0);
    try store.answered(h, 0, .{ .fact = .{ .block = b, .kind = .process } }, "{\"last_exit\":null,\"foreground\":{\"pid\":8,\"user_id\":0,\"name\":\"python3\",\"argv0\":\"python3\",\"script\":\"/home/a/job.py\"}}", a, 0, 0);
    try testing.expectEqualStrings("python3", f.argv0);
    try testing.expectEqualStrings("job.py", f.process);

    try store.listHosts(h, "{\"hosts\":[{\"id\":\"host:far\",\"label\":\"far\",\"endpoints\":[\"http://127.0.0.1:9\"],\"icon\":\"computer-laptop\"}]}");
    try testing.expectEqualStrings("computer-laptop", store.hosts.items[1].icon);
    try store.listHosts(h, "{\"hosts\":[{\"id\":\"host:far\",\"label\":\"far\",\"endpoints\":[\"http://127.0.0.1:9\"],\"icon\":\"server\"}]}");
    try testing.expectEqualStrings("server", store.hosts.items[1].icon);

    try testing.expect(!h.ever_up);
    store.apply(h, .{ .up = .{ .gen = 1, .try_index = 0, .client_id = @constCast(""), .host_id = @constCast(""), .api_revision = 27 } });
    try testing.expect(h.ever_up);
    try testing.expectEqual(@as(u32, 27), h.link.api_revision);
    h.streamDropped();
    try testing.expect(h.link.line.ping_now.swap(false, .acq_rel));
    store.woke();
    try testing.expect(h.link.line.ping_now.swap(false, .acq_rel));
    store.apply(h, .{ .down = .{ .reason = .refused, .since_wall_ms = 0 } });
    try testing.expect(h.ever_up);
    h.streamDropped();
    try testing.expect(!h.link.line.ping_now.load(.acquire));
    // A down: the next connection's answer is a block's baseline.
    try testing.expect(!f.status_known);

    // known: a listed host is known once up, on this run or a past one
    // (been_up, from prefs.json), and forgotten when rex stops naming it.
    const far_host = store.hosts.items[1];
    try testing.expect(!far_host.known() and store.been_up.items.items.len == 0);
    store.apply(far_host, .{ .up = .{ .gen = 1, .try_index = 0, .client_id = @constCast(""), .host_id = @constCast(""), .api_revision = control.api_revision } });
    try testing.expect(far_host.known() and store.been_up.items.items.len == 1 and store.been_up.gen == 1);
    try store.been_up.load(store.alloc, &.{ "host:far", "host:later" });
    try testing.expect(store.been_up.items.items.len == 2);
    const later = try store.addHost("later", "host:later", &test_store.nowhere, .{});
    try testing.expect(later.known() and later.conn != .up);
    const never = try store.addHost("never", "host:never", &test_store.nowhere, .{});
    try testing.expect(!never.known());
    try store.added.add(store.alloc, "host:never");
    try testing.expect(never.known());
    try store.listHosts(h, "{\"hosts\":[{\"id\":\"host:far\",\"label\":\"far\",\"endpoints\":[\"http://127.0.0.1:9\"],\"icon\":\"server\"}]}");
    try testing.expect(store.been_up.items.items.len == 1 and std.mem.eql(u8, store.been_up.items.items[0], "host:far"));
    try testing.expect(!store.added.has("host:never"));

    try store.addSession(h, s, "work");
    h.link.up_gen = 2;
    const shell = api.testId(api.BlockId, 5);
    const browser = api.testId(api.BlockId, 6);
    try store.answered(h, 0, .{ .list_blocks = .{ .session = s } }, try std.fmt.allocPrint(a, "{{\"blocks\":[{{\"block_id\":\"{f}\",\"creator_name\":\"com.superlogical.terminal\"}},{{\"block_id\":\"{f}\",\"creator_name\":\"com.superlogical.fs.browser\",\"ui\":[\"terminal\"]}}]}}", .{ shell, browser }), a, 0, 0);
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "com.superlogical.terminal.ports"));
    try testing.expectEqual(@as(usize, 1), test_store.queued(h, "com.superlogical.fs.browser.title"));
    try testing.expectEqual(@as(usize, 0), test_store.queued(h, "com.superlogical.fs.browser.ports"));

    const sf = h.facts.getPtr(shell).?;
    const of_shell: Purpose = .{ .fact = .{ .block = shell, .kind = .ports } };
    const none = "{\"status\":\"ok\",\"ports\":[]}";
    const one = "{\"status\":\"ok\",\"ports\":[{\"port\":5173}]}";
    try store.answered(h, 0, of_shell, none, a, 0, 4);
    try testing.expectEqualStrings(none, sf.ports);
    const raised = h.raised.items.len;
    try ev.send(&store, h, s, shell, 8, "ports_changed", one, a);
    try testing.expectEqualStrings(one, sf.ports);
    try testing.expectEqual(raised + 1, h.raised.items.len);
    try store.answered(h, 0, of_shell, none, a, 0, 7);
    try testing.expectEqualStrings(one, sf.ports);
    const told = h.failures.items.len;
    store.failed(h, 0, .{ .purpose = of_shell, .sent_ns = 0, .method = .of("com.superlogical.terminal.ports"), .counted = false }, .{ .code = .method_not_found, .code_text = "method_not_found", .message = "", .status = 404 }, 0);
    try testing.expectEqual(told, h.failures.items.len);
    try testing.expectEqualStrings(one, sf.ports);
    store.apply(h, .{ .down = .{ .reason = .refused, .since_wall_ms = 0 } });
    try testing.expectEqualStrings("", sf.ports);
    try store.answered(h, 0, of_shell, none, a, 0, 1);
    try testing.expectEqualStrings(none, sf.ports);
}

test "what a box is about stands until rex names it no more: a closed tab, a closed pane, an ended session, a disconnected host's session, a removed host; a disconnected host itself, a detached pane, a down host and answers still on their way keep it" {
    var desk: @import("fixture.zig").Desk = undefined;
    try desk.init();
    defer desk.fx.deinit();
    const store = &desk.fx.store;
    const tab = api.testId(api.WindowId, 3);
    const pane = api.testId(api.BlockId, 12);
    const detached = api.testId(api.BlockId, 20);
    const closed_tab = api.testId(api.WindowId, 99);
    const closed_pane = api.testId(api.BlockId, 99);
    const ended = api.testId(api.SessionId, 99);
    const box = desk.box.handle;
    try testing.expect(store.stands(.{ .host = box, .session = desk.work, .window = closed_tab }));
    desk.box.synced = true;
    const Case = struct { stands: bool, about: About };
    for ([_]Case{
        .{ .stands = true, .about = .{ .host = box } },
        .{ .stands = true, .about = .{ .host = box, .session = desk.work } },
        .{ .stands = false, .about = .{ .host = box, .session = ended } },
        .{ .stands = true, .about = .{ .host = box, .session = desk.work, .window = tab } },
        .{ .stands = false, .about = .{ .host = box, .session = desk.work, .window = closed_tab } },
        .{ .stands = false, .about = .{ .host = box, .session = desk.logs, .window = tab } },
        .{ .stands = true, .about = .{ .host = box, .session = desk.work, .window = tab, .block = pane } },
        .{ .stands = true, .about = .{ .host = box, .session = desk.work, .block = detached } },
        .{ .stands = false, .about = .{ .host = box, .session = desk.work, .block = closed_pane } },
        .{ .stands = false, .about = .{ .host = box, .session = desk.logs, .block = pane } },
        .{ .stands = true, .about = .{ .host = desk.gone.handle, .session = desk.old, .window = closed_tab } },
        .{ .stands = true, .about = .{ .host = desk.rest.handle } },
        .{ .stands = false, .about = .{ .host = desk.rest.handle, .session = ended } },
        .{ .stands = false, .about = .{ .host = store.newHandle() } },
    }, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        try testing.expectEqual(case.stands, store.stands(case.about));
    }
    _ = desk.box.views.swapRemove(desk.work);
    try testing.expect(store.stands(.{ .host = box, .session = desk.work, .window = closed_tab }));
}
