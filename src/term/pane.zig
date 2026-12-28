//! A terminal block's data connection and parsing thread, driven by the desk's requests and dialling only on its leave, with rex's cell size and each image's pixels in the first frame that places it.
//! Building block: The pane worker.
const std = @import("std");
const ghostty = @import("ghostty-vt");
const os = @import("../os.zig");
const api = @import("../rex/api.zig");
const data = @import("../rex/data.zig");
const data_stream = @import("../rex/data_stream.zig");
const DataStream = data_stream.DataStream;
const endpoint = @import("../rex/endpoint.zig");
const rex = @import("../rex/host.zig");
const Thread = @import("../rex/thread.zig").Thread;
const wsc = @import("../ws/websocket_client.zig");
const model = @import("model.zig");
const terminal = @import("terminal.zig");
const ClientTerminal = terminal.ClientTerminal;
const copy_mode = @import("copy_mode.zig");
const clipboard_query = @import("../rex/clipboard_query.zig");
const Guarded = @import("../guarded.zig").Guarded;
const stats = @import("../stats.zig");
const watch = @import("../watch.zig");
const log = @import("../log.zig");
const test_term = @import("test_term.zig");
const test_data = @import("../rex/test_data.zig");
const test_peer = @import("../ws/test_peer.zig");
const test_log = @import("../test_log.zig");

pub const Command = union(enum) {
    ticket: ?[16]u8,
    resumption,
    retry: Retry,
    scroll: i32,
    select: ClientTerminal.Select,
    copy: Copied.To,
    select_all,
    /// A key that types ends the selection, as Ghostty's
    /// selection-clear-on-typing does.
    clear_selection,
    /// Scroll Page Up or Down, and Jump to Previous or Next Prompt: -1 or 1.
    page: i8,
    prompt: i8,
    /// Find's needle, empty to end Find, and Find Next (1) or Previous (-1).
    find: Needle,
    find_step: i8,
    /// Copy mode begins, ends, or runs an op; a yank copies to the clipboard.
    copy_enter,
    copy_exit,
    copy_op: copy_mode.Cmd,
    follow_live,
    check,
};

pub const Retry = enum { woke, link_up };

pub const Want = enum { ticket, resumption };

const Granted = union(enum) {
    resumption,
    ticket: [16]u8,
    no_ticket,

    fn answers(self: Granted, want: Want) bool {
        return (self == .resumption) == (want == .resumption);
    }
};

/// An image generation's displayed pixels as RGBA, carried with the first
/// published frame that places it; none when they can't be copied.
pub const Pixels = struct { generation: u64, width: u32 = 0, height: u32 = 0, rgba: ?[]u8 = null };

pub const Needle = struct {
    buf: [256]u8 = undefined,
    len: u16 = 0,

    pub fn of(text: []const u8) Needle {
        var n: Needle = .{ .len = @intCast(@min(text.len, 256)) };
        @memcpy(n.buf[0..n.len], text[0..n.len]);
        return n;
    }
};

pub const Copied = struct {
    text: []u8,
    to: To,

    pub const To = packed struct { clipboard: bool = true, primary: bool = false };
};

/// The worker's side of Check Pane: its replica's screen when it answered,
/// or null before it has one.
pub const Checked = struct { at_ns: u64, screen: ?ClientTerminal.Check };

const End = enum { stopped, dropped, ended };

pub const Step = enum(u8) { made, ticket_wanted, connect_asked, connect_answered, connect_failed, ticket_delivered, dialled, welcome, reject, snapshot, installed, published, drawn, destroyed };

var next_serial: std.atomic.Value(u16) = .init(1);

/// A pane's figures, written where the work happens and read by any thread.
pub const Stats = struct {
    serial: u16,
    block: api.BlockId,
    host_buf: [32]u8 = undefined,
    host_len: u8 = 0,
    /// decoder.offset(), the count a RESUME sends, mirrored after each drain.
    stream_bytes: stats.Count = .init(0),
    last_byte: stats.Stamp = .{},
    connects: stats.Count = .init(0),
    resumes: stats.Count = .init(0),
    fresh: stats.Count = .init(0),
    drops: stats.Count = .init(0),
    /// The last close code, REJECT reason plus one, and error name; 0 for none.
    close_code: std.atomic.Value(u16) = .init(0),
    reject_reason: std.atomic.Value(u16) = .init(0),
    error_name: std.atomic.Value(usize) = .init(0),
    drain: stats.Timing = .{},
    build: stats.Timing = .{},
    frames: stats.Count = .init(0),
    withheld: stats.Count = .init(0),
    published_gen: stats.Count = .init(0),
    drawn_gen: stats.Count = .init(0),
    /// The oldest byte of the oldest published frame not yet drawn, and of
    /// the bytes not yet in a published frame.
    published_first_rx: stats.Stamp = .{},
    unpublished_since: stats.Stamp = .{},
    steps: [@typeInfo(Step).@"enum".field_names.len]stats.Stamp = @splat(.{}),
    frame_failed: std.atomic.Value(bool) = .init(false),
    /// From a WELCOME to the stream's end, and the dials since the last one.
    stream_open: std.atomic.Value(bool) = .init(false),
    /// rex ended the stream: the worker dials no more.
    stream_ended: std.atomic.Value(bool) = .init(false),
    tries: std.atomic.Value(u32) = .init(0),

    pub fn host(self: *const Stats) []const u8 {
        return self.host_buf[0..self.host_len];
    }

    pub fn errorName(self: *const Stats) ?[]const u8 {
        const at = self.error_name.load(.monotonic);
        return if (at == 0) null else std.mem.span(@as([*:0]const u8, @ptrFromInt(at)));
    }

    fn failed(self: *Stats, err: anyerror) void {
        self.error_name.store(@intFromPtr(@errorName(err).ptr), .monotonic);
    }

    pub fn stampOf(self: *const Stats, s: Step) ?u64 {
        return self.steps[@backingInt(s)].get();
    }

    /// Stamps a step without a line, for one another side logged.
    pub fn stamp(self: *Stats, s: Step, now_ns: u64) void {
        self.steps[@backingInt(s)].set(now_ns);
    }

    /// Stamps a step and logs its path line, timed from the pane's making.
    pub fn step(self: *Stats, s: Step, now_ns: u64, comptime fmt: []const u8, args: anytype) void {
        self.stamp(s, now_ns);
        const ms = (now_ns -| (self.stampOf(.made) orelse now_ns)) / std.time.ns_per_ms;
        log.line(.{ .pane = self.serial }, "path", "block={f} host={f} step={t} ms={d}" ++ (if (fmt.len > 0) " " else "") ++ fmt, .{ self.block, log.q(self.host()), s, ms } ++ args);
    }

    /// The main thread's draw of generation `gen`: the first since a
    /// connect stamps the drawn step.
    pub fn drew(self: *Stats, gen: u64, now_ns: u64) void {
        self.drawn_gen.store(gen, .monotonic);
        const published = self.stampOf(.published) orelse return;
        if (published > (self.stampOf(.drawn) orelse 0)) self.step(.drawn, now_ns, "", .{});
    }

    /// The receipt of the oldest byte not yet drawn, or null when none waits.
    pub fn oldestUndrawn(self: *const Stats) ?u64 {
        if (self.published_gen.load(.monotonic) != self.drawn_gen.load(.monotonic)) return self.published_first_rx.get();
        return self.unpublished_since.get();
    }
};

/// The worker's latency bookkeeping: the oldest byte not yet in a published
/// frame, kept across publishes withheld while synchronized output is on.
pub const Tally = struct {
    unpublished_since: u64 = 0,
    held: bool = false,
    /// When the hold in progress ends by itself, 0 with none.
    hold_until: u64 = 0,
    /// The terminal's count of synchronized output begins, as last seen.
    starts: u64 = 0,
    last_rx: u64 = 0,
    burst: u64 = 0,

    const quiet_ns: u64 = 25 * std.time.ns_per_ms;
    const steady_ns: u64 = 100 * std.time.ns_per_ms;

    /// How long synchronized output holds frames: Ghostty ends a hold a
    /// second after the program last began it (termio/Thread.zig's
    /// sync_reset_ms), so a program that never ends one is still drawn.
    pub const hold_ns = std.time.ns_per_s;

    /// The terminal's count of begins at now: a new begin holds frames for
    /// another second from now.
    pub fn began(self: *Tally, starts: u64, now_ns: u64) void {
        if (starts == self.starts) return;
        self.starts = starts;
        self.hold_until = now_ns + hold_ns;
    }

    pub fn holdEnded(self: Tally, now_ns: u64) bool {
        return self.hold_until != 0 and now_ns >= self.hold_until;
    }

    /// How long the worker may wait for bytes before the hold ends: -1 with
    /// no hold.
    pub fn holdWaitMs(self: Tally, now_ns: u64) i32 {
        if (self.hold_until == 0) return -1;
        if (now_ns >= self.hold_until) return 0;
        return @intCast(std.math.divCeil(u64, self.hold_until - now_ns, std.time.ns_per_ms) catch unreachable);
    }

    fn paused(self: Tally, now_ns: u64) bool {
        const steady = self.last_rx -| self.burst >= steady_ns;
        return now_ns -| self.last_rx >= if (steady) steady_ns else quiet_ns;
    }

    pub fn received(self: *Tally, rx_ns: u64) void {
        if (self.unpublished_since == 0) self.unpublished_since = rx_ns;
        if (self.paused(rx_ns)) self.burst = rx_ns;
        self.last_rx = rx_ns;
    }

    /// True at the first publish withheld since the last frame.
    /// A hold with no begin seen, as a snapshot carries, runs from now.
    pub fn withheld(self: *Tally, now_ns: u64) bool {
        if (self.hold_until == 0) self.hold_until = now_ns + hold_ns;
        defer self.held = true;
        return !self.held;
    }

    pub fn published(self: *Tally, now_ns: u64) struct { first_rx: u64, was_held: bool, burst: u64 } {
        defer self.* = .{ .starts = self.starts, .last_rx = self.last_rx, .burst = self.burst };
        return .{ .first_rx = self.unpublished_since, .was_held = self.held, .burst = if (self.unpublished_since == 0 and self.paused(now_ns)) now_ns else self.burst };
    }
};

pub const Pane = struct {
    alloc: std.mem.Allocator,
    session: api.SessionId,
    block: api.BlockId,
    dial: endpoint.Try,
    wake: rex.Wake,
    thread: Thread,
    shared: Guarded(Shared) = .{ .value = .{} },
    stats: Stats,
    /// The longest a drain runs before it publishes: a frame. The pane draws at
    /// most once a frame, so publishing more often is wasted, and a program that
    /// writes without a pause would otherwise show nothing until it paused.
    frame_ms: std.atomic.Value(i64),
    waits_ms: []const i64 = &rex.backoff_ms,
    /// The worker's spells, and the hold while synchronized output is on.
    worker_watch: watch.Entry = .{},
    hold_watch: watch.Entry = .{},

    pub const Shared = struct {
        commands: std.ArrayList(Command) = .empty,
        viewport: ?model.Viewport = null,
        generation: u64 = 0,
        /// The viewport's oldest byte's receipt, and its publish.
        first_rx_ns: u64 = 0,
        publish_ns: u64 = 0,
        burst_ns: u64 = 0,
        want: ?Want = null,
        /// Set when the stream drops, before the wake; the desk takes it.
        dropped: bool = false,
        copied: ?Copied = null,
        /// Whether copy mode is on as far as the person has asked: set by
        /// the commands that begin and end it, in the order they are sent, so
        /// a key pressed right after reads it before the worker has run them;
        /// cleared by the worker only when copy mode is lost to the screen.
        /// The window routes keys by it, never by the frame last published.
        copy_on: bool = false,
        checked: ?Checked = null,
        clip_query: ?clipboard_query.Terminator = null,
        /// The pixels of each generation a published frame is the first to
        /// place, until a draw takes them with the frame; one the newest
        /// frame doesn't place is dropped.
        pixels: std.ArrayList(Pixels) = .empty,
    };

    /// `host` labels the pane's log lines.
    pub fn create(a: std.mem.Allocator, session: api.SessionId, block: api.BlockId, t: endpoint.Try, wake: rex.Wake, host: []const u8, frame_ms: i64, waits_ms: []const i64) !*Pane {
        // Before the worker exists: the decoder is process-wide and the
        // worker reads it as it parses.
        terminal.usePngDecoder();
        const self = try a.create(Pane);
        errdefer a.destroy(self);
        const dial = try t.dupe(a);
        errdefer dial.free(a);
        const thread: Thread = try .init();
        errdefer thread.close();
        self.* = .{ .alloc = a, .session = session, .block = block, .dial = dial, .wake = wake, .thread = thread, .stats = .{ .serial = next_serial.fetchAdd(1, .monotonic), .block = block }, .frame_ms = .init(frame_ms), .waits_ms = waits_ms };
        const st = &self.stats;
        st.host_len = @intCast(@min(host.len, st.host_buf.len));
        @memcpy(st.host_buf[0..st.host_len], host[0..st.host_len]);
        st.step(.made, os.monotonicNs(), "", .{});
        self.worker_watch.who = .{ .pane = st.serial };
        self.hold_watch.who = .{ .pane = st.serial };
        watch.registry.join(&self.worker_watch);
        watch.registry.join(&self.hold_watch);
        self.thread.start(Worker.run, .{self}) catch |err| {
            watch.registry.leave(&self.worker_watch);
            watch.registry.leave(&self.hold_watch);
            return err;
        };
        return self;
    }

    pub fn destroy(self: *Pane) void {
        self.thread.stop();
        watch.registry.leave(&self.worker_watch);
        watch.registry.leave(&self.hold_watch);
        self.stats.step(.destroyed, os.monotonicNs(), "", .{});
        self.thread.close();
        const shared = self.shared.lock();
        if (shared.viewport) |*v| v.deinit();
        if (shared.copied) |c| self.alloc.free(c.text);
        shared.commands.deinit(self.alloc);
        for (shared.pixels.items) |p| if (p.rgba) |rgba| self.alloc.free(rgba);
        shared.pixels.deinit(self.alloc);
        self.shared.unlock();
        self.dial.free(self.alloc);
        self.alloc.destroy(self);
    }

    pub fn send(self: *Pane, command: Command) void {
        const shared = self.shared.lock();
        shared.commands.append(self.alloc, command) catch {};
        switch (command) {
            .copy_enter => shared.copy_on = true,
            .copy_exit => shared.copy_on = false,
            .copy_op => |cmd| if (copy_mode.ends(cmd)) {
                shared.copy_on = false;
            },
            else => {},
        }
        self.shared.unlock();
        if (command == .retry) self.thread.end();
        self.thread.poke();
    }

    pub fn takeWant(self: *Pane) ?Want {
        const shared = self.shared.lock();
        defer self.shared.unlock();
        const want = shared.want orelse return null;
        shared.want = null;
        return want;
    }

    pub fn takeDropped(self: *Pane) bool {
        const shared = self.shared.lock();
        defer self.shared.unlock();
        const dropped = shared.dropped;
        shared.dropped = false;
        return dropped;
    }

    pub fn takeClipQuery(self: *Pane) ?clipboard_query.Terminator {
        const shared = self.shared.lock();
        defer self.shared.unlock();
        const q = shared.clip_query;
        shared.clip_query = null;
        return q;
    }

    pub fn takeChecked(self: *Pane) ?Checked {
        const shared = self.shared.lock();
        defer self.shared.unlock();
        const got = shared.checked;
        shared.checked = null;
        return got;
    }

    pub fn takeCopied(self: *Pane) ?Copied {
        const shared = self.shared.lock();
        defer self.shared.unlock();
        const text = shared.copied;
        shared.copied = null;
        return text;
    }
};

const Worker = struct {
    pane: *Pane,
    stream: DataStream,
    terminal: ?*ClientTerminal = null,
    granted: ?Granted = null,
    backoff: rex.Backoff = .{},
    scanner: clipboard_query.Scanner = .{},
    tally: Tally = .{},
    /// The first frame after a WELCOME is a path step.
    published_since_welcome: bool = false,
    /// The program's exit code once the stream says it exited, for every
    /// frame after.
    exited: ?i32 = null,
    retry: ?Retry = null,
    /// Find has more to search: the worker pokes itself to go on.
    finding: bool = false,
    /// An image's pixels failed to copy: logged once.
    image_failed: bool = false,
    /// The images the frame last published places.
    placed: []const model.ImagePlacement = &.{},

    fn run(pane: *Pane) void {
        pane.worker_watch.bindThread();
        pane.hold_watch.bindThread();
        var self: Worker = .{ .pane = pane, .stream = DataStream.init(pane.alloc), .backoff = .{ .waits_ms = pane.waits_ms } };
        defer self.deinit();
        while (!pane.thread.stopped()) {
            const ticket: ?[16]u8 = switch (self.awaitLeave() orelse return) {
                .resumption => null,
                .ticket => |held| held,
                .no_ticket => {
                    log.line(self.who(), "close", "at=ticket why=no-ticket", .{});
                    if (!self.backoff.waitOut(&self)) return;
                    continue;
                },
            };
            os.drain(pane.thread.ends);
            if (pane.thread.stopped()) return;
            var prng = std.Random.DefaultPrng.init(os.monotonicNs());
            var conn: wsc.Connection = undefined;
            self.mark().begin(.dial, pane.stats.serial, watch.nowMs());
            _ = pane.stats.tries.fetchAdd(1, .monotonic);
            rex.dialWs(pane.alloc, pane.dial, &conn, prng.random(), data.data_path, data.data_subprotocol, &pane.thread, 1 << 20, null) catch |err| {
                if (self.interrupted(err)) continue;
                pane.stats.failed(err);
                log.line(self.who(), "close", "at=dial err={t}", .{err});
                if (!self.backoff.waitOut(&self)) return;
                continue;
            };
            pane.stats.step(.dialled, os.monotonicNs(), "", .{});
            defer conn.deinit();
            const opened: Opened = self.open(&conn.client, ticket) catch |err| blk: {
                if (self.interrupted(err)) continue;
                self.refused(err);
                break :blk .refused;
            };
            switch (opened) {
                .serving => {},
                .fresh => continue,
                .refused => {
                    if (!self.backoff.waitOut(&self)) return;
                    continue;
                },
            }
            conn.client.quiet = null;
            const end = self.serve(&conn.client);
            if (end == .ended) pane.stats.stream_ended.store(true, .monotonic);
            pane.stats.stream_open.store(false, .monotonic);
            if (end == .dropped) {
                pane.shared.lock().dropped = true;
                pane.shared.unlock();
            }
            self.wake();
            switch (end) {
                .stopped => return,
                .dropped => {
                    _ = pane.stats.drops.fetchAdd(1, .monotonic);
                    if (!self.backoff.waitOut(&self)) return;
                },
                .ended => {
                    while (self.idle(-1, .ended)) {}
                    return;
                },
            }
        }
    }

    fn deinit(self: *Worker) void {
        self.stream.deinit();
        self.pane.alloc.free(self.placed);
        if (self.terminal) |t| t.deinit();
    }

    fn mark(self: *Worker) *watch.Mark {
        return &self.pane.worker_watch.mark;
    }

    fn who(self: *Worker) log.Who {
        return .{ .pane = self.pane.stats.serial };
    }

    const Opened = enum { serving, refused, fresh };

    fn interrupted(self: *Worker, err: anyerror) bool {
        if (err != error.Stopping or self.pane.thread.stopped()) return false;
        self.backoff.restart();
        return true;
    }

    fn open(self: *Worker, client: *wsc.Client, ticket: ?[16]u8) !Opened {
        const st = &self.pane.stats;
        if (self.stream.welcome != null) {
            self.mark().begin(.handshake, st.serial, watch.nowMs());
            switch (try self.stream.resumeOn(client)) {
                .resumed => {
                    _ = st.resumes.fetchAdd(1, .monotonic);
                    self.welcomed("resume");
                    return .serving;
                },
                .needs_fresh => |why| {
                    _ = st.fresh.fetchAdd(1, .monotonic);
                    switch (why) {
                        .rejected => |reason| {
                            st.reject_reason.store(@as(u16, reason) + 1, .monotonic);
                            log.line(self.who(), "fresh", "why=rejected reason={d}", .{reason});
                        },
                        else => log.line(self.who(), "fresh", "why={t}", .{why}),
                    }
                    self.stream.deinit();
                    self.stream = DataStream.init(self.pane.alloc);
                    return .fresh;
                },
            }
        }
        const held = ticket orelse return .refused;
        self.mark().begin(.handshake, st.serial, watch.nowMs());
        self.stream.hello(client, held) catch |err| {
            if (err == error.Stopping) return err;
            self.refused(err);
            return .refused;
        };
        _ = st.connects.fetchAdd(1, .monotonic);
        self.welcomed("hello");
        return .serving;
    }

    fn welcomed(self: *Worker, kind: []const u8) void {
        self.published_since_welcome = false;
        self.pane.stats.stream_open.store(true, .monotonic);
        self.wake();
        self.pane.stats.tries.store(0, .monotonic);
        self.backoff.up(os.now());
        self.pane.stats.step(.welcome, os.monotonicNs(), "kind={s}", .{kind});
    }

    pub fn sleep(self: *Worker, timeout_ms: i32) bool {
        return self.idle(timeout_ms, .retry);
    }

    pub fn retried(self: *Worker) bool {
        return self.retry != null;
    }

    pub fn now(_: *Worker) i64 {
        return os.now();
    }

    /// A HELLO or RESUME that got no WELCOME: a REJECT, a close or an error.
    fn refused(self: *Worker, err: anyerror) void {
        const st = &self.pane.stats;
        if (err == error.Rejected) if (self.stream.rejected_reason) |reason| {
            st.reject_reason.store(@as(u16, reason) + 1, .monotonic);
            st.step(.reject, os.monotonicNs(), "reason={d}", .{reason});
            return;
        };
        if (err == error.Closed) if (self.stream.close) |closed| {
            st.close_code.store(closed.code orelse 0, .monotonic);
            log.line(self.who(), "close", "at=handshake code={?d} reason={f}", .{ closed.code, log.q(closed.reason) });
            return;
        };
        st.failed(err);
        log.line(self.who(), "close", "at=handshake err={t}", .{err});
    }

    fn awaitLeave(self: *Worker) ?Granted {
        const want: Want = if (self.stream.welcome == null) .ticket else .resumption;
        self.ask(want);
        if (want == .ticket) self.pane.stats.step(.ticket_wanted, os.monotonicNs(), "", .{});
        var spell = false;
        while (true) {
            if (self.granted) |granted| {
                self.granted = null;
                if (granted.answers(want)) {
                    self.pane.shared.lock().want = null;
                    self.pane.shared.unlock();
                    return granted;
                }
            }
            if (!spell and self.taken()) {
                spell = true;
                self.mark().begin(.ticket, self.pane.stats.serial, watch.nowMs());
            }
            if (!self.idle(-1, if (spell) .ticket else .retry)) return null;
            if (self.retry != null) {
                self.retry = null;
                if (spell and want == .ticket) {
                    spell = false;
                    self.ask(want);
                }
            }
        }
    }

    fn ask(self: *Worker, want: Want) void {
        self.pane.shared.lock().want = want;
        self.pane.shared.unlock();
        self.wake();
    }

    fn taken(self: *Worker) bool {
        defer self.pane.shared.unlock();
        return self.pane.shared.lock().want == null;
    }

    fn wake(self: *Worker) void {
        self.pane.wake.func(self.pane.wake.ctx);
    }

    /// Waits for the pipe, resting as `phase` unless it waits within the
    /// ticket spell; the commands that woke it are work.
    fn idle(self: *Worker, timeout_ms: i32, phase: watch.Phase) bool {
        const resting = phase != .ticket;
        if (resting) self.mark().rest(phase, watch.nowMs());
        if (!self.pane.thread.sleep(timeout_ms)) return false;
        if (resting) self.mark().begin(.work, self.pane.stats.serial, watch.nowMs());
        self.runCommands();
        return true;
    }

    fn serve(self: *Worker, client: *wsc.Client) End {
        const st = &self.pane.stats;
        // rex pings data connections as it does the control link, and
        // answers ours: a stream that stops answering is resumed.
        var keepalive = rex.Keepalive.init(client.clock.monoMs(), client.conn.received);
        self.retry = null;
        while (true) {
            keepalive.heard(client.conn.received);
            if (keepalive.due(client.clock.monoMs())) |due| switch (due) {
                .ping => client.ping("") catch |err| return self.dropped(err),
                .give_up => if (client.silent() catch |err| return self.dropped(err)) {
                    log.line(self.who(), "close", "at=keepalive rx={d}", .{self.stream.decoder.offset()});
                    return .dropped;
                },
            };
            var extra = [_]std.posix.pollfd{.{ .fd = self.pane.thread.pipe[0], .events = std.posix.POLL.IN, .revents = 0 }};
            self.mark().rest(.socket, watch.nowMs());
            const hold = self.tally.holdWaitMs(os.monotonicNs());
            const ping = keepalive.waitMs(client.clock.monoMs());
            const readied = client.waitReadable(&extra, if (hold < 0) ping else @min(hold, ping)) catch |err| return self.dropped(err);
            const woke_ns = os.monotonicNs();
            self.mark().begin(.work, st.serial, @truncate(woke_ns / std.time.ns_per_ms));
            if (readied == .timeout) {
                if (self.tally.holdEnded(woke_ns)) self.publish();
                continue;
            }
            if (readied == .extra or readied == .socket_and_extra) {
                os.drain(self.pane.thread.pipe);
                if (self.pane.thread.stopped()) {
                    client.close(1000, "") catch {};
                    return .stopped;
                }
                self.runCommands();
                if (self.retry) |why| switch (why) {
                    .woke => keepalive.pingNow(client.clock.monoMs()),
                    .link_up => keepalive.linkUp(client.clock.monoMs()),
                };
                self.retry = null;
            }
            if (readied == .extra) continue;
            _ = self.mark().label(.drain, st.serial);
            var messages: u64 = 0;
            var changed = false;
            // Measured on the client's clock, the one its waits run on.
            const frame_end = client.clock.monoMs() +| self.pane.frame_ms.load(.monotonic);
            while (client.clock.monoMs() < frame_end) {
                const next = (self.stream.nextBefore(client, client.clock.monoMs() + 1) catch |err| {
                    self.drained(woke_ns, messages);
                    return self.dropped(err);
                }) orelse break;
                switch (next) {
                    .data => |events| {
                        const rx_ns = os.monotonicNs();
                        messages += 1;
                        st.last_byte.set(rx_ns);
                        self.tally.received(rx_ns);
                        if (st.unpublished_since.get() == null) st.unpublished_since.set(self.tally.unpublished_since);
                        for (events) |event| {
                            self.apply(event) catch |err| {
                                self.drained(woke_ns, messages);
                                return self.dropped(err);
                            };
                            changed = true;
                        }
                    },
                    .closed => |closed| {
                        if (changed) self.publish();
                        self.drained(woke_ns, messages);
                        st.close_code.store(closed.code orelse 0, .monotonic);
                        log.line(self.who(), "close", "code={?d} reason={f} rx={d}", .{ closed.code, log.q(closed.reason), self.stream.decoder.offset() });
                        return if (closed.code == data_stream.stream_end_code or closed.code == 1000) .ended else .dropped;
                    },
                }
            }
            if (changed) self.publish();
            self.drained(woke_ns, messages);
        }
    }

    fn drained(self: *Worker, woke_ns: u64, messages: u64) void {
        if (messages == 0) return;
        const st = &self.pane.stats;
        st.drain.since(woke_ns, os.monotonicNs());
        st.stream_bytes.store(self.stream.decoder.offset(), .monotonic);
    }

    fn dropped(self: *Worker, err: anyerror) End {
        if (self.pane.thread.stopped()) return .stopped;
        self.pane.stats.failed(err);
        log.line(self.who(), "close", "err={t} rx={d}", .{ err, self.stream.decoder.offset() });
        return .dropped;
    }

    fn apply(self: *Worker, event: data.StreamData) !void {
        switch (event) {
            .snapshot => |bytes| {
                const st = &self.pane.stats;
                const old = self.mark().label(.snapshot, st.serial);
                defer self.mark().back(old);
                const got_ns = os.monotonicNs();
                st.step(.snapshot, got_ns, "bytes={d} since_welcome_ms={d}", .{ bytes.len, (got_ns -| (st.stampOf(.welcome) orelse got_ns)) / std.time.ns_per_ms });
                self.scanner = .{};
                try self.install(bytes);
                const done_ns = os.monotonicNs();
                st.step(.installed, done_ns, "decode_ms={d}", .{(done_ns - got_ns) / std.time.ns_per_ms});
            },
            .live => |bytes| {
                if (self.scanner.feed(bytes)) |q| {
                    self.pane.shared.lock().clip_query = q;
                    self.pane.shared.unlock();
                    self.wake();
                }
                const old = self.mark().label(.feed, self.pane.stats.serial);
                defer self.mark().back(old);
                if (self.terminal) |t| try t.feedVT(bytes);
            },
            .geometry => |g| if (self.terminal) |t| if (model.validGeometry(g.cols, g.rows)) {
                log.line(self.who(), "resized", "block={f} cols={d} rows={d} cell_w={d} cell_h={d} owner={?f}", .{ self.pane.block, g.cols, g.rows, g.cell_width_px, g.cell_height_px, g.owner });
                try t.applyServerGeometry(g.cols, g.rows, g.cell_width_px, g.cell_height_px);
            },
            .ended => |code| self.exited = code,
        }
    }

    fn install(self: *Worker, bytes: []const u8) !void {
        const fresh = try ClientTerminal.createFromSnapshot(self.pane.alloc, std.Io.failing, bytes);
        errdefer fresh.deinit();
        const prior = self.terminal;
        const distance = if (prior) |old| blk: {
            const bar = old.engine.screens.active.pages.scrollbar();
            break :blk bar.total -| bar.len -| bar.offset;
        } else 0;
        fresh.clearSelection();
        fresh.followLive();
        if (distance > 0) _ = try fresh.restoreScroll(distance);
        if (prior) |old| {
            if (old.find) |*f| fresh.findSet(f.search.needle());
            if (old.copy != null) {
                const shared = self.pane.shared.lock();
                shared.copy_on = false;
                self.pane.shared.unlock();
            }
            old.deinit();
        }
        self.terminal = fresh;
    }

    fn runCommands(self: *Worker) void {
        const old = self.mark().label(.command, self.pane.stats.serial);
        defer self.mark().back(old);
        const shared = self.pane.shared.lock();
        const list = shared.commands.toOwnedSlice(self.pane.alloc) catch {
            self.pane.shared.unlock();
            return;
        };
        self.pane.shared.unlock();
        defer self.pane.alloc.free(list);
        var changed = self.finding;
        for (list) |command| switch (command) {
            .ticket => |t| self.granted = if (t) |held| .{ .ticket = held } else .no_ticket,
            .resumption => self.granted = .resumption,
            .retry => |why| if (self.retry != .link_up) {
                self.retry = why;
            },
            .check => self.answerCheck(),
            // A key with no selection to end publishes nothing.
            .clear_selection => if (self.terminal) |t| if (t.engine.screens.active.selection != null) {
                t.clearSelection();
                changed = true;
            },
            .follow_live => if (self.terminal) |t| if (t.copy == null and !t.engine.screens.active.viewportIsBottom()) {
                t.followLive();
                changed = true;
            },
            else => if (self.terminal) |t| {
                self.runOn(t, command);
                changed = true;
            },
        };
        if (changed) self.publish();
    }

    fn runOn(self: *Worker, t: *ClientTerminal, c: Command) void {
        switch (c) {
            .scroll => |rows| t.scroll(rows),
            .select => |s| t.select(s) catch {},
            .select_all => t.selectAll() catch {},
            .page => |n| t.scrollPages(n),
            .prompt => |n| t.jumpPrompt(n),
            .find => |n| t.findSet(n.buf[0..n.len]),
            .find_step => |n| t.findMove(n),
            .copy => |to| self.offerCopied(t.copySelection(self.pane.alloc) catch return, to),
            .copy_enter => t.copyEnter(),
            .copy_exit => t.copyExit(),
            .copy_op => |cmd| if (t.copyDo(cmd)) |text| self.offerCopied(text, .{}),
            .ticket, .resumption, .retry, .check, .clear_selection, .follow_live => {},
        }
    }

    fn offerCopied(self: *Worker, text: []u8, to: Copied.To) void {
        const shared = self.pane.shared.lock();
        defer self.pane.shared.unlock();
        if (shared.copied) |old| self.pane.alloc.free(old.text);
        shared.copied = .{ .text = text, .to = to };
    }

    /// The pixels of each generation a frame places that the frame published
    /// before it didn't, copied once outside the pane's lock, so the draw
    /// uploads them before it draws the frame, as Ghostty's renderer does;
    /// none when they can't be copied. `placed` becomes the frame's.
    fn firstPlaced(self: *Worker, t: *ClientTerminal, images: []const model.ImagePlacement) std.ArrayList(Pixels) {
        const a = self.pane.alloc;
        var fresh: std.ArrayList(Pixels) = .empty;
        var lost = false;
        for (images, 0..) |p, i| if (!placesGeneration(self.placed, p.generation) and !placesGeneration(images[0..i], p.generation)) {
            const got = pixelsOf(a, t, p.image_id, p.generation) catch |err| blk: {
                if (!self.image_failed) log.line(self.who(), "image-failed", "id={d} err={t}", .{ p.image_id, err });
                self.image_failed = true;
                break :blk Pixels{ .generation = p.generation };
            };
            fresh.append(a, got) catch {
                if (got.rgba) |rgba| a.free(rgba);
                lost = true;
            };
        };
        a.free(self.placed);
        // Lost pixels are carried again by the next frame.
        self.placed = if (lost) &.{} else a.dupe(model.ImagePlacement, images) catch &.{};
        return fresh;
    }

    /// Check Pane's nom side: the replica's synchronized output, screen
    /// and text hash, taken between waits.
    fn answerCheck(self: *Worker) void {
        const screen = if (self.terminal) |t| t.check(self.pane.alloc) catch null else null;
        const shared = self.pane.shared.lock();
        shared.checked = .{ .at_ns = os.monotonicNs(), .screen = screen };
        self.pane.shared.unlock();
        self.wake();
    }

    /// Publishes a frame, unless synchronized output is on: then the
    /// publish is withheld, and the hold is a spell until the next frame.
    fn publish(self: *Worker) void {
        const t = self.terminal orelse return;
        self.finding = t.findStep();
        if (self.finding) self.pane.thread.poke();
        const st = &self.pane.stats;
        if (t.engine.modes.get(.synchronized_output)) {
            const now_ns = os.monotonicNs();
            self.tally.began(t.sync_starts, now_ns);
            const first = self.tally.withheld(now_ns);
            if (!self.tally.holdEnded(now_ns)) {
                _ = st.withheld.fetchAdd(1, .monotonic);
                if (first) self.pane.hold_watch.mark.begin(.held, st.serial, watch.nowMs());
                return;
            }
            t.endSynchronizedOutput();
            log.line(self.who(), "hold-ended", "block={f} withheld={d}", .{ self.pane.block, st.withheld.load(.monotonic) });
        }
        const old = self.mark().label(.build, st.serial);
        defer self.mark().back(old);
        const build_ns = os.monotonicNs();
        var frame = t.frame() catch |err| {
            if (!st.frame_failed.swap(true, .monotonic)) log.line(self.who(), "frame-failed", "err={t}", .{err});
            return;
        };
        frame.exited = self.exited;
        var fresh = self.firstPlaced(t, frame.images);
        const lock_ns = os.monotonicNs();
        st.build.since(build_ns, lock_ns);
        _ = self.mark().label(.lock, st.serial);
        const shared = self.pane.shared.lock();
        if (t.takeCopyLost()) shared.copy_on = false;
        const publish_ns = os.monotonicNs();
        const tally = self.tally.published(publish_ns);
        var i: usize = 0;
        while (i < shared.pixels.items.len) {
            if (placesGeneration(frame.images, shared.pixels.items[i].generation)) i += 1 else if (shared.pixels.swapRemove(i).rgba) |rgba| self.pane.alloc.free(rgba);
        }
        shared.pixels.appendSlice(self.pane.alloc, fresh.items) catch {
            for (fresh.items) |p| if (p.rgba) |rgba| self.pane.alloc.free(rgba);
            self.pane.alloc.free(self.placed);
            self.placed = &.{};
        };
        fresh.deinit(self.pane.alloc);
        if (shared.viewport) |*prior| prior.deinit();
        shared.viewport = frame;
        frame = undefined;
        shared.first_rx_ns = tally.first_rx;
        shared.publish_ns = publish_ns;
        shared.burst_ns = tally.burst;
        shared.generation +%= 1;
        const gen = shared.generation;
        self.pane.shared.unlock();
        if (st.published_gen.load(.monotonic) == st.drawn_gen.load(.monotonic)) {
            if (tally.first_rx != 0) st.published_first_rx.set(tally.first_rx) else st.published_first_rx.clear();
        } else if (st.published_first_rx.get() == null and tally.first_rx != 0) st.published_first_rx.set(tally.first_rx);
        st.published_gen.store(gen, .monotonic);
        st.unpublished_since.clear();
        _ = st.frames.fetchAdd(1, .monotonic);
        if (tally.was_held) self.pane.hold_watch.mark.rest(.off, watch.nowMs());
        if (!self.published_since_welcome) {
            self.published_since_welcome = true;
            st.step(.published, publish_ns, "gen={d}", .{gen});
        }
        self.wake();
    }
};

fn placesGeneration(images: []const model.ImagePlacement, generation: u64) bool {
    for (images) |p| if (p.generation == generation) return true;
    return false;
}

/// An image's displayed pixels as RGBA, when the active screen holds it at
/// that generation and they have all arrived; else none.
fn pixelsOf(a: std.mem.Allocator, t: *ClientTerminal, image_id: u32, generation: u64) !Pixels {
    const image = t.engine.screens.active.kitty_images.imageById(image_id) orelse return .{ .generation = generation };
    if (image.generation != generation) return .{ .generation = generation };
    const bytes = image.renderData().bytes() orelse return .{ .generation = generation };
    return .{ .generation = generation, .width = image.width, .height = image.height, .rgba = try ghostty.kitty.graphics.pixel.rgbaFromFormat(a, image.format, bytes) };
}

test "a tally keeps the oldest byte across a withheld publish and gives it to the next frame, and each frame says which burst of output it is from" {
    var t: Tally = .{};
    t.received(100);
    t.received(200);
    try std.testing.expect(t.withheld(250));
    t.received(300);
    try std.testing.expect(!t.withheld(350));
    try std.testing.expectEqual(@as(u64, 100), t.unpublished_since);
    const frame = t.published(400);
    try std.testing.expectEqual(@as(u64, 100), frame.first_rx);
    try std.testing.expect(frame.was_held);
    try std.testing.expectEqual(@as(u64, 0), t.unpublished_since);
    t.received(400);
    const next = t.published(450);
    try std.testing.expectEqual(@as(u64, 400), next.first_rx);
    try std.testing.expect(!next.was_held);
    try std.testing.expectEqual(@as(u64, 0), t.published(500).first_rx);

    // A hold the program began ends a second later, and not before: a new
    // begin moves the end on, and the frame after clears it.
    const s = Tally.hold_ns;
    var h: Tally = .{};
    try std.testing.expectEqual(@as(i32, -1), h.holdWaitMs(0));
    h.began(1, 1000);
    try std.testing.expect(h.withheld(1000));
    try std.testing.expect(!h.holdEnded(1000 + s - 1));
    try std.testing.expectEqual(@as(i32, 1), h.holdWaitMs(1000 + s - 1));
    h.began(2, 1000 + s / 2);
    try std.testing.expect(!h.holdEnded(1000 + s));
    try std.testing.expect(h.holdEnded(1000 + s / 2 + s));
    try std.testing.expectEqual(@as(i32, 0), h.holdWaitMs(1000 + s / 2 + s));
    try std.testing.expect(h.published(2000 + s).was_held);
    try std.testing.expectEqual(@as(i32, -1), h.holdWaitMs(2000 + s));
    // A hold the snapshot carried, with no begin seen, runs from its first
    // withheld publish.
    h.began(2, 5000);
    try std.testing.expect(h.withheld(5000));
    try std.testing.expect(!h.holdEnded(5000 + s - 1));
    try std.testing.expect(h.holdEnded(5000 + s));

    const ms = std.time.ns_per_ms;
    var b: Tally = .{};
    for ([_]struct { rx: []const u64, at: u64, burst: u64 }{
        .{ .rx = &.{ 1000, 1003, 1019 }, .at = 1020, .burst = 1000 },
        .{ .rx = &.{ 1021, 1039 }, .at = 1040, .burst = 1000 },
        .{ .rx = &.{1064}, .at = 1066, .burst = 1064 },
        .{ .rx = &.{1088}, .at = 1090, .burst = 1064 },
        .{ .rx = &.{}, .at = 1113, .burst = 1113 },
        .{ .rx = &.{1116}, .at = 1120, .burst = 1116 },
        .{ .rx = &.{ 1136, 1156, 1176, 1196, 1216 }, .at = 1220, .burst = 1116 },
        .{ .rx = &.{1243}, .at = 1245, .burst = 1116 },
        .{ .rx = &.{}, .at = 1300, .burst = 1116 },
        .{ .rx = &.{1343}, .at = 1345, .burst = 1343 },
    }) |step| {
        errdefer std.debug.print("the frame at {d} ms\n", .{step.at});
        for (step.rx) |rx| b.received(rx * ms);
        try std.testing.expectEqual(step.burst * ms, b.published(step.at * ms).burst);
    }
}

test "the first frame that places an image generation carries its RGBA, once; a frame after one without it carries it again, and pixels no draw took go with the first frame that doesn't place them" {
    const a = std.testing.allocator;
    const block = api.testId(api.BlockId, 1);
    var pane: Pane = .{ .alloc = a, .session = api.testId(api.SessionId, 1), .block = block, .dial = undefined, .wake = .{ .func = &test_data.noWake }, .thread = try .init(), .stats = .{ .serial = 1, .block = block }, .frame_ms = undefined };
    defer pane.thread.close();
    var w: Worker = .{ .pane = &pane, .stream = undefined, .terminal = try test_term.clientAt(a, 16, 4, 8, 16, "") };
    defer w.terminal.?.deinit();
    defer a.free(w.placed);
    const shared = &pane.shared.value;
    defer shared.viewport.?.deinit();
    defer shared.pixels.deinit(a);
    const steps = [_]struct { vt: []const u8, carried: usize }{
        // A 2x2 RGB image, red, green, blue and white, placed at the cursor.
        .{ .vt = "\x1b_Ga=T,i=7,t=d,f=24,s=2,v=2;/wAAAP8AAAD/////\x1b\\", .carried = 1 },
        // Placed again by the next frame, and taken by a draw: nothing more.
        .{ .vt = "", .carried = 0 },
        // A frame without it, then one placing it again: carried again.
        .{ .vt = "\x1b_Ga=d,d=a\x1b\\", .carried = 0 },
        .{ .vt = "\x1b_Ga=p,i=7\x1b\\", .carried = 1 },
        // Sent again with new pixels before a draw took the last: only the
        // new generation stays.
        .{ .vt = "\x1b_Ga=T,i=7,t=d,f=24,s=2,v=2;AAAA/wAAAP8AAAAA\x1b\\", .carried = 1 },
    };
    for (steps, 0..) |step, n| {
        try w.terminal.?.feedVT(step.vt);
        w.publish();
        try std.testing.expectEqual(step.carried, shared.pixels.items.len);
        const now = w.terminal.?.engine.screens.active.kitty_images.imageById(7).?.generation;
        for (shared.pixels.items) |p| try std.testing.expectEqual(now, p.generation);
        if (n == 0) try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255 }, shared.pixels.items[0].rgba.?);
        if (n == 3) continue;
        for (shared.pixels.items) |p| a.free(p.rgba.?);
        shared.pixels.clearRetainingCapacity();
    }
}

test "a program's exit is kept for the frames after it, and a resize carries the server's cell size into the terminal" {
    const a = std.testing.allocator;
    // A resize's log line names the pane and its block.
    var pane: Pane = undefined;
    pane.block = api.testId(api.BlockId, 1);
    pane.stats = .{ .serial = 1, .block = pane.block };
    var w: Worker = .{ .pane = &pane, .stream = undefined };
    const client = try test_term.clientAt(a, 16, 4, 0, 0, "");
    defer client.deinit();
    w.terminal = client;
    try std.testing.expectEqual(@as(?i32, null), w.exited);
    try w.apply(.{ .ended = 3 });
    try std.testing.expectEqual(@as(?i32, 3), w.exited);
    try w.apply(.{ .geometry = .{ .cols = 80, .rows = 24, .cell_width_px = 8, .cell_height_px = 16 } });
    try std.testing.expectEqual(@as(?i32, 3), w.exited);
    try std.testing.expectEqual([2]u32{ 640, 384 }, [2]u32{ client.engine.width_px, client.engine.height_px });
    // The same grid with a new cell size is still a change.
    try w.apply(.{ .geometry = .{ .cols = 80, .rows = 24, .cell_width_px = 10, .cell_height_px = 20 } });
    try std.testing.expectEqual([2]u32{ 800, 480 }, [2]u32{ client.engine.width_px, client.engine.height_px });
}

test "a program that writes without a pause is published once a frame of the client's clock, not only when it pauses" {
    const a = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const key = "nom pane drain keys";
    // The pane's frame, as gui hands it.
    const frame_ms = 16;
    // Three frames' worth of a message a millisecond, then the end.
    var chunks: std.ArrayList([]const u8) = .empty;
    try chunks.append(arena, try test_peer.accept101(arena, key[0..16].*, data.data_subprotocol));
    for (0..3 * frame_ms) |_| try chunks.append(arena, try test_peer.peerFrame(arena, 0x82, "x"));
    try chunks.append(arena, try test_peer.peerFrame(arena, 0x88, "\x03\xe8"));
    var reader = test_peer.ChunkedReader.init(chunks.items);
    var driven: test_peer.Driven = undefined;
    try driven.initReader(a, key, &reader.interface, .{});
    defer driven.deinit();
    try driven.client.connect(data.data_path, "localhost", data.data_subprotocol);
    // Each message is there a millisecond into the drain's wait for it.
    driven.wait.ready_result = .readable;
    // A wait a message and one a frame: a drain on another clock than the
    // waits' stops reading and spins on them, until a wait past twice the
    // chunks fails and ends the stream at once.
    driven.wait.most_calls = 2 * chunks.items.len;
    const block = api.testId(api.BlockId, 1);
    var pane: Pane = .{ .alloc = a, .session = api.testId(api.SessionId, 1), .block = block, .dial = undefined, .wake = .{ .func = &test_data.noWake }, .thread = try .init(), .stats = .{ .serial = 1, .block = block }, .frame_ms = .init(frame_ms) };
    defer pane.thread.close();
    var w: Worker = .{ .pane = &pane, .stream = DataStream.init(a), .terminal = try test_term.clientAt(a, 16, 4, 8, 16, "") };
    defer w.deinit();
    defer pane.shared.value.viewport.?.deinit();
    // A stream past its snapshot.
    w.stream.decoder.start(1);
    w.stream.decoder.phase = .live;
    const end = w.serve(&driven.client);
    try std.testing.expectEqual(@as(u64, 3), pane.stats.frames.load(.monotonic));
    try std.testing.expectEqual(End.ended, end);
}

test "the oldest undrawn byte is the oldest undrawn frame's, else the bytes not yet published" {
    var st: Stats = .{ .serial = 1, .block = api.testId(api.BlockId, 1) };
    try std.testing.expectEqual(@as(?u64, null), st.oldestUndrawn());
    st.unpublished_since.set(50);
    try std.testing.expectEqual(@as(?u64, 50), st.oldestUndrawn());
    st.published_first_rx.set(40);
    st.published_gen.store(2, .monotonic);
    st.drawn_gen.store(1, .monotonic);
    try std.testing.expectEqual(@as(?u64, 40), st.oldestUndrawn());
    st.drew(2, 90);
    try std.testing.expectEqual(@as(?u64, 50), st.oldestUndrawn());
}

test "a pane whose dial fails waits its schedule's waits before asking for a ticket again, and a retry ends a long wait at once; a retry ends a dial at once, which asks for a ticket again, and another command ends none, with no failure counted, and a retry taken while it waits for its ticket cuts no dial, and a retry that ends a dial restarts its schedule; a refused RESUME asks for a fresh ticket at once, and a stream that held 10 s resumes at once; a serving stream whose ping is unanswered as its host's link comes up drops at once, with no second ping" {
    const Wanted = struct {
        fn ticket(pane: *Pane, wake: [2]std.posix.fd_t, by_ns: u64) !void {
            while (os.monotonicNs() < by_ns) {
                if (pane.takeWant()) |want| return std.testing.expectEqual(Want.ticket, want);
                _ = test_log.readyWithin(wake[0], 20);
                os.drain(wake);
            }
            return error.TestNeverWanted;
        }
    };
    var wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(wake);
    const waits = [_]i64{ 5, 10, 20, 60_000 };
    const pane = try Pane.create(std.testing.allocator, api.testId(api.SessionId, 1), api.testId(api.BlockId, 2), .{ .unix = "/nonexistent/nom-test/server.sock" }, .{ .ctx = &wake, .func = test_data.pipeWake }, "test", 16, &waits);
    defer pane.destroy();
    const by = os.monotonicNs() + 1500 * std.time.ns_per_ms;
    for (0..4) |_| {
        try Wanted.ticket(pane, wake, by);
        pane.send(.{ .ticket = @splat(1) });
    }
    try std.testing.expectError(error.TestNeverWanted, Wanted.ticket(pane, wake, os.monotonicNs() + 100 * std.time.ns_per_ms));
    pane.send(.{ .retry = .woke });
    try Wanted.ticket(pane, wake, os.monotonicNs() + 1500 * std.time.ns_per_ms);

    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var mute = try address.listen(os.io(), .{});
    defer mute.socket.close(os.io());
    var dialled_wake = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true });
    defer os.closePipe(dialled_wake);
    const dialling = try Pane.create(std.testing.allocator, api.testId(api.SessionId, 1), api.testId(api.BlockId, 3), .{ .tcp = .{ .host = "127.0.0.1", .port = mute.socket.address.getPort(), .tls = false } }, .{ .ctx = &dialled_wake, .func = test_data.pipeWake }, "test", 16, &waits);
    defer dialling.destroy();
    try Wanted.ticket(dialling, dialled_wake, os.monotonicNs() + 1500 * std.time.ns_per_ms);
    dialling.send(.{ .ticket = @splat(1) });
    try std.testing.expect(test_log.readyWithin(mute.socket.handle, 5000));
    var first = try mute.accept(os.io());
    defer first.close(os.io());
    dialling.send(.clear_selection);
    try std.testing.expectError(error.TestNeverWanted, Wanted.ticket(dialling, dialled_wake, os.monotonicNs() + 300 * std.time.ns_per_ms));
    dialling.send(.{ .retry = .woke });
    try Wanted.ticket(dialling, dialled_wake, os.monotonicNs() + 1000 * std.time.ns_per_ms);
    dialling.send(.{ .retry = .woke });
    dialling.send(.{ .ticket = @splat(1) });
    try std.testing.expect(test_log.readyWithin(mute.socket.handle, 1000));
    try std.testing.expectError(error.TestNeverWanted, Wanted.ticket(dialling, dialled_wake, os.monotonicNs() + 300 * std.time.ns_per_ms));
    try std.testing.expect(dialling.stats.errorName() == null);

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const recording = try test_data.recorded.load(arena, @embedFile("../rex/testdata/data/resume_rejected.jsonl"));
    var streams: [2]test_peer.Driven = undefined;
    for (&streams, recording.connections[0..2]) |*driven, connection| {
        try driven.initWith(std.testing.allocator, test_data.harness.key_seq, try test_data.harness.peerStream(arena, connection), .{ .max_message_bytes = data_stream.max_message_bytes });
        try driven.client.connect(data.data_path, "localhost", data.data_subprotocol);
    }
    defer for (&streams) |*driven| driven.deinit();
    const block = api.testId(api.BlockId, 2);
    var held: Pane = .{ .alloc = std.testing.allocator, .session = api.testId(api.SessionId, 1), .block = block, .dial = undefined, .wake = .{ .func = &test_data.noWake }, .thread = try .init(), .stats = .{ .serial = 1, .block = block }, .frame_ms = undefined };
    defer held.thread.close();
    var w: Worker = .{ .pane = &held, .stream = DataStream.init(std.testing.allocator), .backoff = .{ .waits_ms = waits[3..] } };
    defer w.stream.deinit();
    try std.testing.expectEqual(Worker.Opened.serving, try w.open(&streams[0].client, recording.connections[0].sent[1..17].*));
    var dropped: test_data.Seen = .{};
    try std.testing.expect((try test_data.drain(&w.stream, &streams[0].client, arena, &dropped)) == null);
    w.backoff.failures = 3;
    try std.testing.expect(w.interrupted(error.Stopping));
    try std.testing.expectEqual(0, w.backoff.failures);
    try std.testing.expectEqual(Worker.Opened.fresh, try w.open(&streams[1].client, null));
    w.backoff.up(os.now() - rex.held_up_ms);
    const lost = os.now();
    try std.testing.expect(w.backoff.waitOut(&w));
    try std.testing.expect(os.now() - lost < 1000);

    var unanswered: test_peer.Driven = undefined;
    const key = "nom pane retry keys!";
    try unanswered.initWith(std.testing.allocator, key, try test_peer.accept101(arena, key[0..16].*, data.data_subprotocol), .{});
    defer unanswered.deinit();
    try unanswered.client.connect(data.data_path, "localhost", data.data_subprotocol);
    unanswered.wait.ready_result = .extra;
    unanswered.wait.most_calls = 20;
    held.wake = .{ .ctx = &held, .func = struct {
        fn hostUp(ctx: ?*anyopaque) void {
            const pane_up: *Pane = @ptrCast(@alignCast(ctx.?));
            pane_up.send(.{ .retry = .link_up });
        }
    }.hostUp };
    held.send(.{ .retry = .woke });
    held.send(.check);
    try std.testing.expectEqual(End.dropped, w.serve(&unanswered.client));
    const pings = try test_peer.unmaskClientFrames(arena, unanswered.writer.written(), 0x9);
    try std.testing.expectEqual(@as(usize, 1), pings.len);
}
