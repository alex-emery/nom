//! Audio decisions: whether a host offers this desk its microphone or speaker block, each wanted stream's steps, from finding or making the block to its half-close and disown, run over the store, and the notice for one that ended by itself.
const std = @import("std");
const log = @import("../log.zig");
const api = @import("../rex/api.zig");
const data = @import("../rex/data.zig");
const endpoint = @import("../rex/endpoint.zig");
const rex = @import("../rex/host.zig");
const rex_audio = @import("../rex/audio.zig");
const status = @import("status.zig");
const toasts = @import("toasts.zig");
const store_mod = @import("store.zig");
const Host = store_mod.Host;
const HostHandle = store_mod.HostHandle;
const Store = store_mod.Store;
const End = rex_audio.End;

pub const Flavor = rex_audio.Flavor;

pub const Offer = enum { offered, down, this_computer, unknown, no_flavor, old_server, no_session };

pub fn offer(store: *const Store, h: *const Host, flavor: Flavor) Offer {
    if (!h.isUp()) return .down;
    if (thisComputer(store, h)) return .this_computer;
    const flavors = h.audio_flavors orelse return .unknown;
    if (!flavors.contains(flavor)) return .no_flavor;
    if (flavor == .speaker and h.link.api_revision < rex_audio.speaker_revision) return .old_server;
    if (h.sessions.items.len == 0) return .no_session;
    return .offered;
}

fn thisComputer(store: *const Store, h: *const Host) bool {
    if (h.listed_id.len == 0) return true;
    if (h.host_id.len == 0) return false;
    for (store.hosts.items) |own| if (own.listed_id.len == 0 and std.mem.eql(u8, own.host_id, h.host_id)) return true;
    return false;
}

pub fn blockOf(listed: []const api.ListedBlock, flavor: Flavor) ?api.BlockId {
    for (listed) |b| if (b.kind() == .audio and std.mem.eql(u8, b.flavor, flavor.name())) if (b.block_id) |id| return id;
    return null;
}

pub const Step = union(enum) { none, attach, list, make, take: api.BlockId, connect: api.BlockId, open: [16]u8, grant: ?[16]u8, ping, close: End, end: End, disown: api.BlockId, finish };

pub const Ask = enum { attach, make, take, connect };

pub const Line = struct {
    host: HostHandle,
    flavor: Flavor,
    owner: store_mod.Owner,
    want: bool = true,
    phase: Phase = .find,
    session: ?api.SessionId = null,
    block: ?api.BlockId = null,
    listed: bool = false,
    gen: ?u64 = null,
    wants: bool = false,
    asking: bool = false,
    backoff: rex.Backoff = .{},
    due_ms: ?i64 = null,
    unsaid_since: ?u64 = null,

    pub const Phase = union(enum) { find, listing, asked: Ask, streaming, disowning };

    pub fn next(self: *Line, h: ?*Host) Step {
        const host = h orelse return if (self.phase == .streaming) .{ .close = .host_removed } else .finish;
        if (!self.want) return switch (self.phase) {
            .streaming => .{ .close = .turned_off },
            .asked, .disowning => .none,
            .find, .listing => if (self.asking) .none else if (host.isUp() and self.mine(host)) self.disown() else .finish,
        };
        if (!host.isUp()) return .none;
        const new_up = self.gen != host.link.up_gen;
        switch (self.phase) {
            .find => {
                if (self.due_ms != null and !new_up) return .none;
                self.due_ms = null;
                if (self.sessionGone(host)) {
                    self.session = null;
                    self.block = null;
                }
                if (self.session == null) self.session = host.joined orelse if (host.sessions.items.len > 0) host.sessions.items[0].id else return .none;
                self.gen = host.link.up_gen;
                self.phase = .{ .asked = .attach };
                return .attach;
            },
            .listing => {
                if (new_up or self.sessionGone(host)) return self.refind(host);
                const s = self.session.?;
                if (host.asking(.list_blocks, s) != null) return .none;
                if (host.listed.get(s) == null) return .{ .end = .unavailable };
                self.block = blockOf(host.listedBlocks(s), self.flavor);
                self.listed = self.block != null;
                const b = self.block orelse {
                    self.phase = .{ .asked = .make };
                    return .make;
                };
                self.phase = .{ .asked = .take };
                return .{ .take = b };
            },
            .streaming => {
                if (self.sessionGone(host)) return .{ .close = .session_gone };
                if (self.blockGone(host)) return .{ .close = .block_gone };
                if (new_up) {
                    if (!host.link.resumed) return .{ .close = .host_lost };
                    self.gen = host.link.up_gen;
                    return .ping;
                }
                if (!self.wants or self.asking) return .none;
                self.wants = false;
                self.asking = true;
                return .{ .connect = self.block.? };
            },
            .asked, .disowning => return .none,
        }
    }

    fn sessionGone(self: *const Line, host: *const Host) bool {
        const s = self.session orelse return false;
        return host.synced and host.session(s) == null;
    }

    fn blockGone(self: *Line, host: *Host) bool {
        const s = self.session.?;
        if (host.asking(.list_blocks, s) != null) return false;
        for (host.listedBlocks(s)) |b| if (b.block_id) |id| if (id.eql(self.block.?)) {
            self.listed = true;
            return false;
        };
        return self.listed;
    }

    fn lostItsHost(self: *const Line, host: *const Host) bool {
        if (!host.isUp()) return true;
        return self.gen != null and self.gen != host.link.up_gen;
    }

    fn refind(self: *Line, host: *Host) Step {
        if (!self.flavor.reopens()) return .{ .end = .session_gone };
        self.phase = .find;
        return self.next(host);
    }

    fn mine(self: *const Line, host: *const Host) bool {
        const b = self.block orelse return false;
        const me = host.client_id orelse return false;
        const s = self.session orelse return false;
        for (host.listedBlocks(s)) |listed| if (listed.block_id) |id| if (id.eql(b)) {
            const owner = listed.owner orelse return false;
            return owner.eql(me);
        };
        return false;
    }

    fn disown(self: *Line) Step {
        self.phase = .disowning;
        return .{ .disown = self.block.? };
    }

    pub fn answered(self: *Line, h: *Host, ok: bool, body: []const u8, arena: std.mem.Allocator) Step {
        if (self.asking) {
            self.asking = false;
            if (self.phase != .streaming) return self.next(h);
            return .{ .grant = ticketOf(ok, body, arena) };
        }
        switch (self.phase) {
            .asked => |ask| {
                if (self.sessionGone(h)) return self.refind(h);
                if (!ok) return .{ .end = .unavailable };
                switch (ask) {
                    .attach => {
                        if (!self.want) return .finish;
                        self.phase = .listing;
                        return .list;
                    },
                    .make => {
                        const made = api.parse(struct { block_id: ?api.BlockId = null }, arena, body) catch return .{ .end = .unavailable };
                        self.block = made.block_id orelse return .{ .end = .unavailable };
                        if (!self.want) return self.disown();
                        self.phase = .{ .asked = .take };
                        return .{ .take = self.block.? };
                    },
                    .take => {
                        if (!self.want) return self.disown();
                        self.phase = .{ .asked = .connect };
                        return .{ .connect = self.block.? };
                    },
                    .connect => {
                        const ticket = ticketOf(ok, body, arena) orelse return .{ .end = .unavailable };
                        if (!self.want) return self.disown();
                        self.phase = .streaming;
                        return .{ .open = ticket };
                    },
                }
            },
            .disowning => {
                self.phase = .find;
                return if (self.want) self.next(h) else .finish;
            },
            .find, .listing, .streaming => return .none,
        }
    }
};

fn ticketOf(ok: bool, body: []const u8, arena: std.mem.Allocator) ?[16]u8 {
    if (!ok) return null;
    const got = api.parse(struct { ticket: []const u8 = "" }, arena, body) catch return null;
    return data.decodeTicket(got.ticket) catch null;
}

fn again(flavor: Flavor, end: End) bool {
    return flavor.reopens() and switch (end) {
        .dropped, .closed, .stopped, .host_lost, .session_gone, .block_gone => true,
        .taken, .device_busy, .unavailable, .failed_here, .turned_off, .host_removed, .asleep => false,
    };
}

const Status = struct {
    ready: bool = false,
    problems: ?[]const struct { code: []const u8 = "", message: []const u8 = "" } = null,
    source: ?struct { client_id: []const u8 = "", streaming: bool = false } = null,
};

fn statusSeq(h: *const Host, block: ?api.BlockId) u64 {
    const facts = h.factsOf(block orelse return 0) orelse return 0;
    return facts.audio_seq;
}

fn rexHasStream(h: *const Host, block: ?api.BlockId, arena: std.mem.Allocator) bool {
    const facts = h.factsOf(block orelse return false) orelse return false;
    const said = api.parse(Status, arena, facts.audio) catch return false;
    const source = said.source orelse return false;
    const me = h.client_id orelse return false;
    return said.ready and source.streaming and std.mem.eql(u8, source.client_id, &me.text());
}

fn problemOf(h: *const Host, block: ?api.BlockId, arena: std.mem.Allocator, buf: []u8) []const u8 {
    const facts = h.factsOf(block orelse return "") orelse return "";
    const said = api.parse(Status, arena, facts.audio) catch return "";
    if (said.ready) return "";
    for (said.problems orelse &.{}) |problem| {
        if (std.mem.eql(u8, problem.code, "starting")) continue;
        const words = status.plain(buf, problem.message);
        if (words.len > 0) return words;
    }
    return "";
}

fn keyOf(host: HostHandle, flavor: Flavor) toasts.Key {
    return .{ .audio = .{ .host = host, .flavor = flavor } };
}

fn offNotice(h: *const Host, flavor: Flavor, end: End, problem: []const u8) toasts.Toast {
    const words: struct { off: []const u8, broken: []const u8 } = switch (flavor) {
        .microphone => .{ .off = "Microphone off", .broken = "This computer\u{2019}s microphone isn\u{2019}t working." },
        .speaker => .{ .off = "Speaker off", .broken = "This computer\u{2019}s speaker isn\u{2019}t working." },
    };
    const warns = end == .failed_here or problem.len > 0;
    return .{
        .key = keyOf(h.handle, flavor),
        .kind = if (warns) .warning else .info,
        .icon = if (warns) .warning else .none,
        .title = h.name,
        .body = if (end == .failed_here) words.broken else if (problem.len > 0) problem else words.off,
        .stays = true,
    };
}

fn onNotice(h: *const Host, flavor: Flavor) toasts.Toast {
    return .{ .key = keyOf(h.handle, flavor), .title = h.name, .body = "Microphone on" };
}

pub const Say = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, toasts.Key, ?toasts.Toast) void,

    pub const quiet: Say = .{ .ctx = undefined, .func = drop };

    fn drop(_: *anyopaque, _: toasts.Key, _: ?toasts.Toast) void {}
};

pub const Engine = struct {
    ctx: *anyopaque,
    open: *const fn (*anyopaque, *const Line, endpoint.Try, [16]u8) bool,
    close: *const fn (*anyopaque, *const Line) void,
    news: *const fn (*anyopaque, *const Line) rex_audio.News,
    grant: *const fn (*anyopaque, *const Line, ?[16]u8) void,
    retry: *const fn (*anyopaque, *const Line) void,
};

pub const Lines = struct {
    alloc: std.mem.Allocator,
    store: *Store,
    engine: Engine,
    say: Say = .quiet,
    lines: std.ArrayList(Line) = .empty,

    pub fn deinit(self: *Lines) void {
        self.stopAll();
        self.lines.deinit(self.alloc);
    }

    pub fn stopAll(self: *Lines) void {
        for (self.lines.items) |*line| {
            if (line.phase == .streaming) self.engine.close(self.engine.ctx, line);
            self.store.close(line.owner);
        }
        self.lines.clearRetainingCapacity();
    }

    pub fn find(self: *Lines, host: HostHandle, flavor: Flavor) ?*Line {
        for (self.lines.items) |*line| if (line.host == host and line.flavor == flavor) return line;
        return null;
    }

    pub fn isOn(self: *Lines, host: HostHandle, flavor: Flavor) bool {
        return if (self.find(host, flavor)) |line| line.want else false;
    }

    pub fn item(self: *Lines, h: *const Host, flavor: Flavor) ?bool {
        const on = self.isOn(h.handle, flavor);
        return if (on or offer(self.store, h, flavor) == .offered) on else null;
    }

    pub fn anywhere(self: *Lines, flavor: Flavor) ?bool {
        var on: ?bool = null;
        for (self.store.hosts.items) |h| if (self.item(h, flavor)) |held| {
            on = held or on orelse false;
        };
        return on;
    }

    pub fn turn(self: *Lines, host: HostHandle, flavor: Flavor, on: bool) Offer {
        const h = self.store.host(host) orelse return .down;
        const offered = offer(self.store, h, flavor);
        self.say.func(self.say.ctx, keyOf(host, flavor), null);
        if (!on) {
            if (self.find(host, flavor)) |line| self.giveUp(h, line, .turned_off);
        } else if (offered == .offered) {
            if (self.find(host, flavor)) |line| {
                line.want = true;
                line.gen = h.link.up_gen;
                line.due_ms = null;
            } else {
                const owner = self.store.open();
                self.lines.append(self.alloc, .{ .host = host, .flavor = flavor, .owner = owner, .backoff = .{ .waits_ms = self.store.waits_ms } }) catch {
                    self.store.close(owner);
                    return .down;
                };
            }
        } else self.say.func(self.say.ctx, keyOf(host, flavor), offNotice(h, flavor, .dropped, ""));
        self.serve();
        return offered;
    }

    pub fn off(self: *Lines, host: HostHandle) void {
        for (std.enums.values(Flavor)) |flavor| _ = self.turn(host, flavor, false);
    }

    pub fn forget(self: *Lines, h: *const Host) void {
        for (self.lines.items) |*line| if (line.host == h.handle) self.giveUp(h, line, .host_removed);
    }

    pub fn serve(self: *Lines) void {
        var i = self.lines.items.len;
        while (i > 0) {
            i -= 1;
            const line = &self.lines.items[i];
            const host = self.store.host(line.host);
            if (line.phase == .streaming) {
                const news = self.engine.news(self.engine.ctx, line);
                if (news.dropped) if (host) |h| h.streamDropped();
                if (news.wants_ticket) line.wants = true;
                if (news.ended) |end| {
                    self.engine.close(self.engine.ctx, line);
                    self.ended(line, end);
                }
            }
            if (line.due_ms) |due| if (due <= self.nowMs()) {
                line.due_ms = null;
            };
            if (host) |h| {
                self.cut(h, line);
                self.sayStarted(h, line);
            }
            self.send(i, line.next(host));
        }
    }

    pub fn waitMs(self: *const Lines) ?u32 {
        var next: ?i64 = null;
        for (self.lines.items) |line| if (line.due_ms) |due| {
            next = @min(next orelse due, due);
        };
        return @intCast(@max(0, (next orelse return null) - self.nowMs()));
    }

    fn nowMs(self: *const Lines) i64 {
        return @intCast(self.store.now() / std.time.ns_per_ms);
    }

    pub fn sleeping(self: *Lines) void {
        for (self.lines.items) |*line| if (!line.flavor.reopens()) self.giveUp(self.store.host(line.host), line, .asleep);
        self.serve();
    }

    pub fn woke(self: *Lines, resumed: bool) void {
        if (resumed) self.sleeping();
        for (self.lines.items) |*line| if (line.phase == .streaming) self.engine.retry(self.engine.ctx, line);
    }

    pub fn outcome(self: *Lines, h: *Host, o: store_mod.Outcome) void {
        const i = for (self.lines.items, 0..) |l, i| {
            if (l.owner == o.owner) break i;
        } else return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const line = &self.lines.items[i];
        const step = if (self.store.host(line.host) == null) line.next(null) else switch (o.result) {
            .lost => blk: {
                if (line.asking) {
                    line.asking = false;
                    line.wants = line.phase == .streaming;
                } else self.ended(line, .dropped);
                break :blk line.next(h);
            },
            .ok, .failed => line.answered(h, o.ok(), o.text(), arena.allocator()),
        };
        self.send(i, step);
    }

    fn ended(self: *Lines, line: *Line, end: End) void {
        line.phase = .find;
        line.wants = false;
        const host = self.store.host(line.host);
        if (!again(line.flavor, end)) return self.giveUp(host, line, end);
        if (!line.want) return;
        line.due_ms = line.backoff.lost(self.nowMs());
        if (host) |h| note(h, line, end);
    }

    fn cut(self: *Lines, h: *const Host, line: *Line) void {
        if (!line.flavor.reopens() and line.lostItsHost(h)) self.giveUp(h, line, .host_lost);
    }

    fn giveUp(self: *Lines, host: ?*const Host, line: *Line, end: End) void {
        if (!line.want) return;
        line.want = false;
        const h = host orelse return;
        note(h, line, end);
        if (end != .turned_off) self.tell(h, line, end);
    }

    fn note(h: *const Host, line: *const Line, end: End) void {
        log.line(h.who(), "audio-ended", "flavor={t} why={t} on={}", .{ line.flavor, end, line.want });
    }

    fn sayStarted(self: *Lines, h: *const Host, line: *Line) void {
        const since = line.unsaid_since orelse return;
        if (!line.want or line.phase != .streaming or statusSeq(h, line.block) == since) return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        if (!rexHasStream(h, line.block, arena.allocator())) return;
        line.unsaid_since = null;
        self.say.func(self.say.ctx, keyOf(line.host, line.flavor), onNotice(h, line.flavor));
    }

    fn tell(self: *Lines, h: *const Host, line: *const Line, end: End) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        var buf: [400]u8 = undefined;
        const problem = if (end == .unavailable or end == .dropped) problemOf(h, line.block, arena.allocator(), &buf) else "";
        self.say.func(self.say.ctx, keyOf(line.host, line.flavor), offNotice(h, line.flavor, end, problem));
    }

    fn send(self: *Lines, i: usize, first: Step) void {
        var step = first;
        while (true) {
            const line = &self.lines.items[i];
            const h = self.store.host(line.host);
            const reply: store_mod.Purpose = .{ .reply = .{ .owner = line.owner } };
            const sent = switch (step) {
                .none => return,
                .finish => {
                    self.store.close(line.owner);
                    _ = self.lines.swapRemove(i);
                    return;
                },
                .list => {
                    h.?.fetchListed(line.session.?);
                    return;
                },
                .attach => h.?.callWith("session.attach", .{ .session_id = line.session.? }, reply),
                .make => h.?.callWith("session.new_block", .{ .session_id = line.session.?, .flavor = line.flavor.name() }, reply),
                .take => |b| h.?.callWith("session.own_block", .{ .session_id = line.session.?, .block_ids = &[_]api.BlockId{b}, .mode = "take" }, reply),
                .connect => |b| h.?.callWith("data.connect", .{ .session_id = line.session.?, .block_id = b, .data_ref_id = rex_audio.data_ref_id, .subprotocol = line.flavor.subprotocol() }, reply),
                .disown => |b| h.?.callWith("session.disown_block", .{ .session_id = line.session.?, .block_ids = &[_]api.BlockId{b} }, reply),
                .open => |ticket| {
                    line.backoff.up(self.nowMs());
                    if (line.flavor == .microphone) line.unsaid_since = statusSeq(h.?, line.block);
                    if (!self.engine.open(self.engine.ctx, line, h.?.dialTry(), ticket)) self.ended(line, .failed_here);
                    step = line.next(h);
                    continue;
                },
                .grant => |ticket| {
                    self.engine.grant(self.engine.ctx, line, ticket);
                    return;
                },
                .ping => {
                    self.engine.retry(self.engine.ctx, line);
                    step = line.next(h);
                    continue;
                },
                .close => |end| {
                    self.engine.close(self.engine.ctx, line);
                    self.ended(line, end);
                    step = line.next(h);
                    continue;
                },
                .end => |end| {
                    self.ended(line, end);
                    step = line.next(h);
                    continue;
                },
            };
            if (sent == null) {
                if (line.phase == .streaming) {
                    line.asking = false;
                    line.wants = true;
                } else self.ended(line, .dropped);
            }
            return;
        }
    }
};
