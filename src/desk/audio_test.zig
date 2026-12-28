//! The audio decisions' tests: the offer, each stream's steps over a store whose rex is answered by hand, and an audio block's status held as rex wrote it.
const std = @import("std");
const api = @import("../rex/api.zig");
const endpoint = @import("../rex/endpoint.zig");
const control = @import("../rex/control.zig");
const test_data = @import("../rex/test_data.zig");
const store_mod = @import("store.zig");
const test_store = @import("test_store.zig");
const audio = @import("audio.zig");
const rex_audio = @import("../rex/audio.zig");
const toasts = @import("toasts.zig");
const rows = @import("rows.zig");
const palette = @import("palette.zig");

const testing = std.testing;
const Host = store_mod.Host;
const Store = store_mod.Store;
const End = rex_audio.End;
const Offer = audio.Offer;
const Line = audio.Line;
const Flavor = audio.Flavor;

const FakeEngine = struct {
    opens: usize = 0,
    closes: usize = 0,
    retries: usize = 0,
    grants: usize = 0,
    refused: usize = 0,
    end: ?End = null,
    dropped: bool = false,
    wants: bool = false,

    fn engine(self: *FakeEngine) audio.Engine {
        return .{ .ctx = self, .open = open, .close = close, .news = news, .grant = grant, .retry = retry };
    }

    fn open(ctx: *anyopaque, _: *const Line, _: endpoint.Try, _: [16]u8) bool {
        const self: *FakeEngine = @ptrCast(@alignCast(ctx));
        self.opens += 1;
        self.end = null;
        return true;
    }

    fn close(ctx: *anyopaque, _: *const Line) void {
        const self: *FakeEngine = @ptrCast(@alignCast(ctx));
        self.closes += 1;
    }

    fn news(ctx: *anyopaque, _: *const Line) rex_audio.News {
        const self: *FakeEngine = @ptrCast(@alignCast(ctx));
        defer self.dropped = false;
        defer self.wants = false;
        return .{ .ended = self.end, .dropped = self.dropped, .wants_ticket = self.wants };
    }

    fn grant(ctx: *anyopaque, _: *const Line, ticket: ?[16]u8) void {
        const self: *FakeEngine = @ptrCast(@alignCast(ctx));
        if (ticket == null) self.refused += 1 else self.grants += 1;
    }

    fn retry(ctx: *anyopaque, _: *const Line) void {
        const self: *FakeEngine = @ptrCast(@alignCast(ctx));
        self.retries += 1;
    }
};

const Rig = struct {
    store: Store,
    engine: FakeEngine = .{},
    lines: audio.Lines = undefined,
    own: *Host = undefined,
    far: *Host = undefined,
    arena: std.heap.ArenaAllocator,
    seq: u64 = 10,
    s: api.SessionId = api.testId(api.SessionId, 1),
    mic: api.BlockId = api.testId(api.BlockId, 30),
    me: api.ClientId = api.testId(api.ClientId, 5),
    flavor: Flavor = .microphone,
    said: std.ArrayList(Said) = .empty,
    cleared: usize = 0,
    clock: test_store.FakeNs = .{ .ns = std.time.ns_per_s },

    const Said = struct { key: toasts.Key, title: []const u8, body: []const u8, kind: toasts.Kind, stays: bool };

    fn heard(ctx: *anyopaque, key: toasts.Key, toast: ?toasts.Toast) void {
        const self: *Rig = @ptrCast(@alignCast(ctx));
        const a = self.arena.allocator();
        const t = toast orelse {
            self.cleared += 1;
            return;
        };
        self.said.append(a, .{ .key = key, .title = a.dupe(u8, t.title) catch "", .body = a.dupe(u8, t.body) catch "", .kind = t.kind, .stays = t.stays }) catch {};
    }

    fn init(self: *Rig) !void {
        self.* = .{ .store = Store.init(testing.allocator, .{ .func = test_data.noWake }), .arena = .init(testing.allocator) };
        self.store.clock = .{ .ctx = &self.clock, .func = test_store.FakeNs.read };
        self.own = try self.store.addHost("own", "", &test_store.nowhere, .{});
        self.far = try self.store.addHost("far", "host:far", &test_store.nowhere, .{});
        self.lines = .{ .alloc = testing.allocator, .store = &self.store, .engine = self.engine.engine(), .say = .{ .ctx = self, .func = heard } };
    }

    fn start(self: *Rig, flavor: Flavor, stage: Stage) !void {
        try self.init();
        errdefer self.deinit();
        self.flavor = flavor;
        try self.ready(self.far, 1);
        try testing.expectEqual(Offer.offered, self.lines.turn(self.far.handle, flavor, true));
        try self.startUpTo(stage);
    }

    fn deinit(self: *Rig) void {
        self.lines.deinit();
        self.store.deinit();
        self.arena.deinit();
    }

    fn serve(self: *Rig) void {
        test_store.serve(&self.store, &self.lines);
    }

    const Up = struct { gen: u64, host_id: []const u8 = "far-host", revision: u32 = control.api_revision, resumed: bool = false, client: ?api.ClientId = null, session: ?api.SessionId = null, sessions: bool = true };

    fn up(self: *Rig, h: *Host, up_: Up) !void {
        const a = self.arena.allocator();
        const s = up_.session orelse self.s;
        const body = if (up_.sessions) try std.fmt.allocPrint(a, "{{\"attach_all\":{{\"sessions\":[{{\"session_id\":\"{f}\",\"label\":\"work\"}}]}},\"attached_sessions\":[{{\"session\":{{\"session_id\":\"{f}\",\"label\":\"work\"}},\"view\":{{\"revision\":1,\"session_id\":\"{f}\"}}}}]}}", .{ s, s, s }) else "{\"attach_all\":{\"sessions\":[]},\"attached_sessions\":[]}";
        const client = try std.fmt.allocPrint(a, "{f}", .{up_.client orelse self.me});
        test_store.upWith(&self.store, h, .{ .gen = up_.gen, .body = body, .resumed = up_.resumed, .client_id = client, .host_id = up_.host_id, .api_revision = up_.revision });
    }

    fn down(self: *Rig, h: *Host) void {
        self.store.apply(h, .{ .down = .{ .reason = .refused, .since_wall_ms = 5, .failed = true } });
    }

    fn answer(self: *Rig, h: *Host, method: []const u8, payload: []const u8) !void {
        const id = test_store.pendingId(h, method) orelse return error.TestNotAsked;
        try self.store.message(h, try std.fmt.allocPrint(self.arena.allocator(), "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":0,\"payload\":{s}}}", .{ id, payload }), 0);
    }

    fn refuse(self: *Rig, h: *Host, method: []const u8) !void {
        const id = test_store.pendingId(h, method) orelse return error.TestNotAsked;
        try self.store.message(h, try std.fmt.allocPrint(self.arena.allocator(), "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":0,\"error\":{{\"code\":\"internal\",\"message\":\"private words\",\"status\":500}}}}", .{id}), 0);
        self.serve();
    }

    fn event(self: *Rig, payload: []const u8) !void {
        self.seq += 1;
        try self.store.message(self.far, try std.fmt.allocPrint(self.arena.allocator(), "{{\"type\":\"event\",\"seq\":{d},\"payload\":{{\"type\":\"session_event\",\"payload\":{{\"session_id\":\"{f}\",\"event\":{s}}}}}}}", .{ self.seq, self.s, payload }), 0);
    }

    fn hostEvent(self: *Rig, kind: []const u8, payload: []const u8) !void {
        self.seq += 1;
        try self.store.message(self.far, try std.fmt.allocPrint(self.arena.allocator(), "{{\"type\":\"event\",\"seq\":{d},\"payload\":{{\"type\":\"{s}\",\"payload\":{s}}}}}", .{ self.seq, kind, payload }), 0);
    }

    fn destroySession(self: *Rig) !void {
        try self.hostEvent("session_destroyed", try std.fmt.allocPrint(self.arena.allocator(), "{{\"session_id\":\"{f}\"}}", .{self.s}));
    }

    fn status(self: *Rig, payload: []const u8) !void {
        try self.event(try std.fmt.allocPrint(self.arena.allocator(), "{{\"type\":\"block_event\",\"payload\":{{\"block_id\":\"{f}\",\"creator_name\":\"com.superlogical.audio\",\"name\":\"status_changed\",\"payload\":{s}}}}}", .{ self.mic, payload }));
    }

    fn creators(self: *Rig, h: *Host, flavors: []const u8) !void {
        try self.answer(h, "block_creator.list", try std.fmt.allocPrint(self.arena.allocator(), "{{\"creators\":[{{\"name\":\"com.superlogical.terminal\",\"flavors\":[{{\"flavor\":\"com.superlogical.terminal.shell\"}}]}},{{\"name\":\"com.superlogical.audio\",\"flavors\":[{s}]}}]}}", .{flavors}));
    }

    fn listed(self: *Rig, h: *Host, with_mic: bool) !void {
        try self.listedOwned(h, with_mic, null);
    }

    fn listedOwned(self: *Rig, h: *Host, with_block: bool, owner: ?api.ClientId) !void {
        try self.listOnce(h, with_block, owner);
        while (test_store.pendingId(h, "session.list_blocks") != null) try self.listOnce(h, with_block, owner);
    }

    fn listOnce(self: *Rig, h: *Host, with_block: bool, owner: ?api.ClientId) !void {
        const a = self.arena.allocator();
        const field = if (owner) |o| try std.fmt.allocPrint(a, ",\"owner\":\"{f}\"", .{o}) else "";
        try self.answer(h, "session.list_blocks", if (with_block) try std.fmt.allocPrint(a, "{{\"blocks\":[{{\"block_id\":\"{f}\",\"label\":\"{t}\",\"creator_name\":\"com.superlogical.audio\",\"flavor\":\"{s}\",\"placement\":\"detached\"{s}}}]}}", .{ self.mic, self.flavor, self.flavor.name(), field }) else "{\"blocks\":[]}");
    }

    fn owned(self: *Rig) !void {
        try self.event(try std.fmt.allocPrint(self.arena.allocator(), "{{\"type\":\"block_owner_changed\",\"payload\":{{\"block_id\":\"{f}\",\"owner\":\"{f}\",\"reason\":\"take\"}}}}", .{ self.mic, self.me }));
        try self.listedOwned(self.far, true, self.me);
    }

    fn ready(self: *Rig, h: *Host, gen: u64) !void {
        try self.up(h, .{ .gen = gen });
        try self.creators(h, both);
    }

    fn back(self: *Rig, h: *Host, gen: u64) !void {
        try self.up(h, .{ .gen = gen, .resumed = true });
        try self.creators(h, both);
    }

    fn attached(self: *Rig) !void {
        try self.answer(self.far, "session.attach", "{}");
        self.serve();
    }

    fn notices(self: *const Rig) usize {
        return self.said.items.len;
    }

    fn streaming(self: *Rig) !void {
        try self.startUpTo(.streaming);
    }

    fn startUpTo(self: *Rig, stage: Stage) !void {
        if (stage == .attaching) return;
        try self.attached();
        if (stage == .listing) return;
        try self.listed(self.far, true);
        self.serve();
        if (stage == .taking) return;
        try self.taken();
        if (stage == .connecting) return;
        try self.answer(self.far, "data.connect", ticket_answer);
        self.serve();
    }

    fn taken(self: *Rig) !void {
        try self.answer(self.far, "session.own_block", "{}");
        self.serve();
        try self.owned();
    }

    fn connected(self: *Rig) !void {
        try self.taken();
        try self.answer(self.far, "data.connect", ticket_answer);
        self.serve();
    }

    fn lookedAgain(self: *Rig, wait_ms: u32) !void {
        const attaches = test_store.queued(self.far, "session.attach");
        try testing.expectEqual(@as(?u32, wait_ms), self.lines.waitMs());
        self.clock.ns += (wait_ms - 1) * std.time.ns_per_ms;
        self.serve();
        try testing.expectEqual(attaches, test_store.queued(self.far, "session.attach"));
        self.clock.ns += std.time.ns_per_ms;
        self.serve();
        try testing.expectEqual(attaches + 1, test_store.queued(self.far, "session.attach"));
        try testing.expectEqual(@as(?u32, null), self.lines.waitMs());
    }

    fn answerWhatIsOut(self: *Rig) !void {
        for ([_][]const u8{ "session.attach", "session.own_block", "data.connect", "session.disown_block" }) |method| {
            if (test_store.pendingId(self.far, method) == null) continue;
            try self.answer(self.far, method, if (std.mem.eql(u8, method, "data.connect")) ticket_answer else "{}");
            self.serve();
        }
    }

    fn saysOpen(self: *Rig, how: struct { ready: bool = true, client: ?api.ClientId = null, open: bool = true, listening: bool = false }) !void {
        const client = how.client orelse self.me;
        try self.status(try std.fmt.allocPrint(self.arena.allocator(), "{{\"flavor\":\"{t}\",\"ready\":{},\"listening\":{},\"source\":{{\"client_id\":\"{f}\",\"streaming\":{}}}}}", .{ self.flavor, how.ready, how.listening, client, how.open }));
    }

    fn microphoneCalls(self: *Rig) [5]usize {
        return .{ test_store.queued(self.far, "session.attach"), test_store.queued(self.far, "session.new_block"), test_store.queued(self.far, "session.own_block"), test_store.queued(self.far, "data.connect"), self.engine.opens };
    }
};

const Stage = enum { attaching, listing, taking, connecting, streaming };

const UnaskedEnd = enum { dropped, closed, taken, device_busy, refused, call_refused, failed_here, host_down, host_back_at_once, host_back_as_a_new_client, session_ended, block_closed, sleeping, woke };

const both = "{\"flavor\":\"com.superlogical.audio.microphone\"},{\"flavor\":\"com.superlogical.audio.speaker\"}";
const ticket_answer = "{\"ticket\":\"AAAAAAAAAAAAAAAAAAAAAA\",\"expires_in_ms\":30000}";

test "a host offers a flavor once it is up, isn't this computer, its block_creator.list names the flavor, and for the speaker its revision is 41" {
    var r: Rig = undefined;
    try r.init();
    defer r.deinit();
    try testing.expectEqual(Offer.down, audio.offer(&r.store, r.far, .microphone));
    try r.up(r.far, .{ .gen = 1, .revision = 40 });
    try testing.expectEqual(@as(usize, 1), test_store.queued(r.far, "block_creator.list"));
    try testing.expectEqual(Offer.unknown, audio.offer(&r.store, r.far, .microphone));
    try r.creators(r.far, "{\"flavor\":\"com.superlogical.audio.microphone\"}");
    try testing.expectEqual(Offer.offered, audio.offer(&r.store, r.far, .microphone));
    try testing.expectEqual(Offer.no_flavor, audio.offer(&r.store, r.far, .speaker));
    r.down(r.far);
    try r.up(r.far, .{ .gen = 2, .revision = 40 });
    try r.creators(r.far, both);
    try testing.expectEqual(Offer.old_server, audio.offer(&r.store, r.far, .speaker));
    r.down(r.far);
    try r.up(r.far, .{ .gen = 3, .revision = 41 });
    try r.creators(r.far, both);
    try testing.expectEqual(Offer.offered, audio.offer(&r.store, r.far, .speaker));
    r.down(r.far);
    try r.up(r.far, .{ .gen = 4, .sessions = false });
    try r.creators(r.far, both);
    try testing.expectEqual(Offer.no_session, audio.offer(&r.store, r.far, .speaker));
}

test "this computer is offered no audio, the desk's own server or a host with its host_id, and turning it on there asks rex nothing and opens no stream" {
    var r: Rig = undefined;
    try r.init();
    defer r.deinit();
    try r.up(r.own, .{ .gen = 1, .host_id = "this-machine" });
    try r.creators(r.own, both);
    try testing.expectEqual(Offer.this_computer, r.lines.turn(r.own.handle, .microphone, true));
    try r.up(r.far, .{ .gen = 1, .host_id = "this-machine" });
    try r.creators(r.far, both);
    try testing.expectEqual(Offer.this_computer, r.lines.turn(r.far.handle, .speaker, true));
    for ([_]*Host{ r.own, r.far }) |h| for ([_][]const u8{ "session.new_block", "session.own_block", "data.connect" }) |method| try testing.expectEqual(@as(usize, 0), test_store.queued(h, method));
    try testing.expectEqual(@as(usize, 0), r.lines.lines.items.len);
    try testing.expectEqual(@as(usize, 0), r.engine.opens);
}

test "a microphone takes the session's block, asks data.connect for the audio subprotocol and opens one stream; turned off it closes the stream and disowns the block rex says it owns, and an engine ended with a stream still open closes it" {
    var r: Rig = undefined;
    try r.start(.microphone, .streaming);
    defer r.deinit();
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(r.far, "\"mode\":\"take\""));
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(r.far, "\"subprotocol\":\"rex.data.audio.microphone.pcm16k.v1\""));
    try testing.expectEqual(@as(usize, 1), r.engine.opens);
    _ = r.lines.turn(r.far.handle, .microphone, false);
    try testing.expectEqual(@as(usize, 1), r.engine.closes);
    try testing.expectEqual(@as(usize, 1), test_store.queued(r.far, "session.disown_block"));
    try r.answer(r.far, "session.disown_block", "{}");
    r.serve();
    try testing.expectEqual(@as(usize, 0), r.lines.lines.items.len);
    _ = r.lines.turn(r.far.handle, .microphone, true);
    try r.streaming();
    try testing.expectEqual(@as(usize, 2), r.engine.opens);
    r.lines.deinit();
    r.lines.lines = .empty;
    try testing.expectEqual(@as(usize, 2), r.engine.closes);
}

test "a session with no block of the flavor gets one made detached, which is then taken" {
    var r: Rig = undefined;
    try r.init();
    defer r.deinit();
    try r.ready(r.far, 1);
    r.flavor = .speaker;
    _ = r.lines.turn(r.far.handle, .speaker, true);
    try r.attached();
    try r.listed(r.far, false);
    r.serve();
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(r.far, "\"flavor\":\"com.superlogical.audio.speaker\""));
    try r.answer(r.far, "session.new_block", try std.fmt.allocPrint(r.arena.allocator(), "{{\"block_id\":\"{f}\",\"revision\":1}}", .{r.mic}));
    r.serve();
    try testing.expectEqual(@as(usize, 1), test_store.queued(r.far, "session.own_block"));
}

test "a speaker's dropped stream has its host's link ping at once, and the same stream opens again: each ticket it asks for is data.connect's, or none when that fails, an ask its host's link lost is asked again once the host is back, a wake and the host's next resumed up retry it, and an up as a new client closes it and takes the block again" {
    var r: Rig = undefined;
    try r.start(.speaker, .streaming);
    defer r.deinit();
    const connects = test_store.queued(r.far, "data.connect");
    r.engine.dropped = true;
    r.serve();
    try testing.expect(r.far.link.line.ping_now.swap(false, .acq_rel));
    r.engine.wants = true;
    r.serve();
    try testing.expectEqual(connects + 1, test_store.queued(r.far, "data.connect"));
    try r.answer(r.far, "data.connect", ticket_answer);
    r.serve();
    try testing.expectEqual(@as(usize, 1), r.engine.grants);
    r.engine.wants = true;
    r.serve();
    try r.answer(r.far, "data.connect", "{}");
    r.serve();
    try testing.expectEqual(@as(usize, 1), r.engine.refused);

    r.lines.woke(true);
    r.serve();
    try testing.expectEqual(@as(usize, 1), r.engine.retries);
    r.down(r.far);
    try r.back(r.far, 2);
    r.serve();
    try testing.expectEqual(@as(usize, 2), r.engine.retries);

    r.engine.wants = true;
    r.serve();
    const asked = test_store.queued(r.far, "data.connect");
    r.down(r.far);
    r.serve();
    try r.back(r.far, 3);
    r.serve();
    try testing.expectEqual(asked + 1, test_store.queued(r.far, "data.connect"));
    try testing.expectEqual(@as(usize, 1), r.engine.opens);
    try testing.expectEqual(@as(usize, 0), r.engine.closes);

    const takes = test_store.queued(r.far, "session.own_block");
    r.down(r.far);
    try r.up(r.far, .{ .gen = 4, .client = api.testId(api.ClientId, 6) });
    r.serve();
    try testing.expectEqual(@as(usize, 1), r.engine.closes);
    try r.attached();
    try r.listed(r.far, true);
    r.serve();
    try testing.expectEqual(takes + 1, test_store.queued(r.far, "session.own_block"));
    const grants = r.engine.grants;
    try r.connected();
    try testing.expectEqual(@as(usize, 2), r.engine.opens);
    try testing.expectEqual(@as(?u64, null), test_store.pendingId(r.far, "data.connect"));
    try testing.expectEqual(grants, r.engine.grants);
}

test "a speaker's end the person didn't ask for is said once and stays: taken or a busy device as Speaker off, this computer's pipeline as not working, and rex's refusal with its status's problem on one clean line, or as Speaker off when the status names none; its stream is closed and its block given up, and nothing takes or opens it again once the host is back" {
    const problem = "{\"flavor\":\"speaker\",\"ready\":false,\"problems\":[{\"code\":\"starting\",\"message\":\"Rex is setting up the speaker.\"},{\"code\":\"sound_server_unavailable\",\"message\":\"No sound\\n server\u{202e} here.\"}]}";
    const cases = [_]struct { end: End, status: ?[]const u8 = null, body: []const u8, kind: toasts.Kind = .info }{
        .{ .end = .taken, .status = problem, .body = "Speaker off" },
        .{ .end = .device_busy, .body = "Speaker off" },
        .{ .end = .failed_here, .body = "This computer\u{2019}s speaker isn\u{2019}t working.", .kind = .warning },
        .{ .end = .unavailable, .status = problem, .body = "No sound server here.", .kind = .warning },
        .{ .end = .unavailable, .body = "Speaker off" },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var r: Rig = undefined;
        try r.start(.speaker, .streaming);
        defer r.deinit();
        if (case.status) |said| try r.status(said);
        r.engine.end = case.end;
        r.serve();
        r.serve();
        try testing.expectEqual(@as(usize, 1), r.notices());
        const notice = r.said.items[0];
        try testing.expect(notice.key.eql(.{ .audio = .{ .host = r.far.handle, .flavor = .speaker } }));
        try testing.expectEqualStrings("far", notice.title);
        try testing.expectEqualStrings(case.body, notice.body);
        try testing.expectEqual(case.kind, notice.kind);
        try testing.expect(notice.stays);
        try testing.expect(!r.lines.isOn(r.far.handle, .speaker));
        try testing.expectEqual(@as(usize, 1), r.engine.closes);
        try testing.expectEqual(@as(usize, 1), test_store.queued(r.far, "session.disown_block"));
        const takes = test_store.queued(r.far, "session.own_block");
        r.down(r.far);
        try r.ready(r.far, 2);
        try r.listed(r.far, true);
        r.serve();
        try testing.expectEqual(@as(usize, 1), r.engine.opens);
        try testing.expectEqual(takes, test_store.queued(r.far, "session.own_block"));
    }
}

test "a call rex refuses turns the speaker off and says so, without rex's words for the call, and so does turning it on as its host goes down, which asks nothing once the host is back; turning it on again closes the notice" {
    var r: Rig = undefined;
    try r.start(.speaker, .taking);
    defer r.deinit();
    try r.refuse(r.far, "session.own_block");
    try testing.expectEqual(@as(usize, 1), r.notices());
    try testing.expectEqualStrings("Speaker off", r.said.items[0].body);
    try testing.expectEqual(@as(usize, 0), test_store.queued(r.far, "data.connect"));
    try testing.expectEqual(@as(usize, 0), r.engine.opens);

    r.down(r.far);
    r.serve();
    const attaches = test_store.queued(r.far, "session.attach");
    try testing.expectEqual(Offer.down, r.lines.turn(r.far.handle, .speaker, true));
    try testing.expectEqual(@as(usize, 2), r.notices());
    try testing.expectEqualStrings("Speaker off", r.said.items[1].body);
    try testing.expect(!r.lines.isOn(r.far.handle, .speaker));
    try r.back(r.far, 2);
    r.serve();
    try testing.expectEqual(attaches, test_store.queued(r.far, "session.attach"));

    const cleared = r.cleared;
    _ = r.lines.turn(r.far.handle, .speaker, true);
    try testing.expectEqual(cleared + 1, r.cleared);
    try testing.expectEqual(@as(usize, 2), r.notices());
}

fn endsAMicrophoneForGood(stage: Stage, how: UnaskedEnd) !void {
    var r: Rig = undefined;
    try r.start(.microphone, stage);
    defer r.deinit();
    const opened = @intFromBool(stage == .streaming);
    try testing.expectEqual(@as(usize, opened), r.engine.opens);
    try testing.expectEqual(@as(usize, 0), r.notices());
    switch (how) {
        .dropped => r.engine.end = .dropped,
        .closed => r.engine.end = .closed,
        .taken => r.engine.end = .taken,
        .device_busy => r.engine.end = .device_busy,
        .refused => r.engine.end = .unavailable,
        .call_refused => try r.refuse(r.far, switch (stage) {
            .attaching => "session.attach",
            .listing => "session.list_blocks",
            .taking => "session.own_block",
            .connecting => "data.connect",
            .streaming => return,
        }),
        .failed_here => r.engine.end = .failed_here,
        .host_down => r.down(r.far),
        .host_back_at_once => {
            r.down(r.far);
            try r.back(r.far, 2);
        },
        .host_back_as_a_new_client => {
            r.down(r.far);
            try r.up(r.far, .{ .gen = 2, .client = api.testId(api.ClientId, 6) });
            try r.creators(r.far, both);
        },
        .session_ended => try r.destroySession(),
        .block_closed => {
            try r.event(try std.fmt.allocPrint(r.arena.allocator(), "{{\"type\":\"block_closed\",\"payload\":{{\"block_id\":\"{f}\",\"reason\":\"closed\"}}}}", .{r.mic}));
            try r.listed(r.far, false);
        },
        .sleeping => r.lines.sleeping(),
        .woke => r.lines.woke(true),
    }
    r.serve();
    try testing.expectEqual(@as(usize, opened), r.engine.closes);
    try r.answerWhatIsOut();
    try testing.expect(!r.lines.isOn(r.far.handle, .microphone));
    try testing.expectEqual(@as(usize, 1), r.notices());
    try testing.expectEqualStrings(if (how == .failed_here) "This computer\u{2019}s microphone isn\u{2019}t working." else "Microphone off", r.said.items[0].body);
    try testing.expect(r.said.items[0].stays);
    const asked = r.microphoneCalls();
    try testing.expectEqual(@as(usize, opened), r.engine.opens);

    r.down(r.far);
    r.serve();
    try r.back(r.far, 3);
    try r.listed(r.far, true);
    r.serve();
    try r.owned();
    try r.saysOpen(.{ .listening = true });
    r.lines.woke(false);
    r.lines.woke(true);
    r.serve();
    try testing.expectEqualDeep(asked, r.microphoneCalls());
    try testing.expectEqual(@as(usize, 1), r.notices());
    try testing.expectEqual(@as(usize, 0), r.lines.lines.items.len);
}

test "a microphone ended by anything but the person is off at once with one notice, while it starts or once it streams, and nothing opens another stream: not its host back up, its block listed again, a program recording there, a wake or a network change" {
    for (std.enums.values(UnaskedEnd)) |how| {
        errdefer std.debug.print("streaming, ended by {t}\n", .{how});
        try endsAMicrophoneForGood(.streaming, how);
    }
    for ([_]Stage{ .attaching, .taking, .connecting }) |stage| {
        errdefer std.debug.print("{t}, its call refused\n", .{stage});
        try endsAMicrophoneForGood(stage, .call_refused);
    }
    for ([_]Stage{ .attaching, .listing, .taking, .connecting }) |stage| for ([_]UnaskedEnd{ .host_down, .host_back_at_once, .host_back_as_a_new_client, .session_ended, .sleeping, .woke }) |how| {
        errdefer std.debug.print("{t}, ended by {t}\n", .{ stage, how });
        try endsAMicrophoneForGood(stage, how);
    };
}

test "a microphone pressed on again while its block is still being given up, on its host's new connection, starts afresh" {
    var r: Rig = undefined;
    try r.start(.microphone, .streaming);
    defer r.deinit();
    r.down(r.far);
    try r.back(r.far, 2);
    r.serve();
    try testing.expect(!r.lines.isOn(r.far.handle, .microphone));
    try testing.expect(test_store.pendingId(r.far, "session.disown_block") != null);
    _ = r.lines.turn(r.far.handle, .microphone, true);
    try r.answer(r.far, "session.disown_block", "{}");
    r.serve();
    try testing.expect(r.lines.isOn(r.far.handle, .microphone));
    try r.streaming();
    try testing.expectEqual(@as(usize, 2), r.engine.opens);
    try testing.expectEqual(@as(usize, 1), r.notices());
}

test "a network change has an open microphone ping and leaves it on" {
    var r: Rig = undefined;
    try r.start(.microphone, .streaming);
    defer r.deinit();
    r.lines.woke(false);
    r.serve();
    try testing.expectEqual(@as(usize, 1), r.engine.retries);
    try testing.expectEqual(@as(usize, 0), r.engine.closes);
    try testing.expect(r.lines.isOn(r.far.handle, .microphone));
}

test "Microphone on is said once, only when rex says this client's stream is open on a device that's ready, and not from what rex said before the stream opened; its end takes the same notice's place" {
    var r: Rig = undefined;
    try r.start(.microphone, .connecting);
    defer r.deinit();
    try r.saysOpen(.{});
    try r.answer(r.far, "data.connect", ticket_answer);
    r.serve();
    try testing.expect(r.lines.isOn(r.far.handle, .microphone));
    try testing.expectEqual(@as(usize, 0), r.notices());
    try r.saysOpen(.{ .ready = false });
    r.serve();
    try testing.expectEqual(@as(usize, 0), r.notices());
    try r.saysOpen(.{ .open = false });
    r.serve();
    try testing.expectEqual(@as(usize, 0), r.notices());
    try r.saysOpen(.{ .client = api.testId(api.ClientId, 9) });
    r.serve();
    try testing.expectEqual(@as(usize, 0), r.notices());
    try r.saysOpen(.{});
    r.serve();
    try testing.expectEqual(@as(usize, 1), r.notices());
    try testing.expectEqualStrings("far", r.said.items[0].title);
    try testing.expectEqualStrings("Microphone on", r.said.items[0].body);
    try testing.expect(!r.said.items[0].stays);
    try testing.expectEqual(toasts.Kind.info, r.said.items[0].kind);
    try r.saysOpen(.{ .listening = true });
    r.serve();
    try testing.expectEqual(@as(usize, 1), r.notices());
    r.down(r.far);
    r.serve();
    try testing.expectEqual(@as(usize, 2), r.notices());
    try testing.expect(r.said.items[1].key.eql(r.said.items[0].key));
}

test "the person's own untick, and every stream turned off at once, close the streams and say nothing" {
    var r: Rig = undefined;
    try r.start(.microphone, .streaming);
    defer r.deinit();
    r.flavor = .speaker;
    _ = r.lines.turn(r.far.handle, .speaker, true);
    try r.streaming();
    try testing.expectEqual(@as(usize, 2), r.engine.opens);
    r.lines.off(r.far.handle);
    try testing.expectEqual(@as(usize, 2), r.engine.closes);
    try testing.expect(!r.lines.isOn(r.far.handle, .microphone));
    try testing.expect(!r.lines.isOn(r.far.handle, .speaker));
    r.lines.forget(r.far);
    try testing.expectEqual(@as(usize, 0), r.notices());
}

test "the menu's item is there where the flavor is offered, ticked while the stream is wanted, whichever session is shown, whose change leaves the stream as it is, and while the host is down" {
    var r: Rig = undefined;
    try r.init();
    defer r.deinit();
    try testing.expectEqual(@as(?bool, null), r.lines.item(r.far, .speaker));
    try r.ready(r.far, 1);
    try testing.expectEqual(@as(?bool, false), r.lines.item(r.far, .speaker));
    r.far.leave();
    try testing.expectEqual(@as(?bool, false), r.lines.item(r.far, .speaker));
    r.flavor = .speaker;
    _ = r.lines.turn(r.far.handle, .speaker, true);
    try testing.expectEqual(@as(?bool, true), r.lines.item(r.far, .speaker));
    try r.streaming();
    const other = api.testId(api.SessionId, 2);
    try r.hostEvent("session_created", try std.fmt.allocPrint(r.arena.allocator(), "{{\"session\":{{\"session_id\":\"{f}\",\"label\":\"other\"}}}}", .{other}));
    r.far.attach(other);
    try r.answer(r.far, "session.attach", try std.fmt.allocPrint(r.arena.allocator(), "{{\"view\":{{\"revision\":1,\"session_id\":\"{f}\"}}}}", .{other}));
    r.serve();
    try testing.expectEqualDeep(@as(?api.SessionId, other), r.far.joined);
    try testing.expectEqual(@as(usize, 0), r.engine.closes);
    try testing.expectEqual(@as(usize, 1), r.engine.opens);
    try testing.expectEqual(@as(?bool, true), r.lines.item(r.far, .speaker));
    r.down(r.far);
    r.serve();
    try testing.expectEqual(@as(?bool, true), r.lines.item(r.far, .speaker));
    _ = r.lines.turn(r.far.handle, .speaker, false);
    try testing.expectEqual(@as(?bool, null), r.lines.item(r.far, .speaker));
    try testing.expectEqual(@as(usize, 0), r.lines.lines.items.len);
}

test "Microphone… and Speaker… list the remote hosts that offer theirs in the sidebar's order, the ones that are on ticked, and a ticked one is highlighted first; this computer and a host that's down are left out; the session button's menu ticks one that is on for some host, and leaves out one no host offers" {
    var r: Rig = undefined;
    try r.init();
    defer r.deinit();
    const a = r.arena.allocator();
    const near = try r.store.addHost("near", "host:near", &test_store.nowhere, .{});
    try r.up(r.own, .{ .gen = 1, .host_id = "this-machine" });
    try r.creators(r.own, both);
    try testing.expectEqual(@as(usize, 0), (try rows.audioPick(a, &r.lines, .microphone)).items.len);
    try testing.expectEqual(@as(?bool, null), r.lines.anywhere(.microphone));
    try r.ready(r.far, 1);
    try r.up(near, .{ .gen = 1, .host_id = "near-host" });
    try r.creators(near, both);
    _ = r.lines.turn(near.handle, .microphone, true);
    const microphones = try rows.audioPick(a, &r.lines, .microphone);
    try testing.expectEqual(@as(usize, 2), microphones.items.len);
    try testing.expectEqualStrings("far", microphones.items[0].title);
    try testing.expectEqualStrings("near", microphones.items[1].title);
    try testing.expectEqualDeep(rows.Pick{ .host = near.handle }, microphones.targets[1]);
    try testing.expectEqualSlices(bool, &.{ false, true }, microphones.ticks);
    try testing.expectEqual(@as(usize, 1), palette.highlight("", &.{ 0, 1 }, microphones.ticks));
    try testing.expectEqualSlices(bool, &.{ false, false }, (try rows.audioPick(a, &r.lines, .speaker)).ticks);
    try testing.expectEqual(@as(?bool, true), r.lines.anywhere(.microphone));
    try testing.expectEqual(@as(?bool, false), r.lines.anywhere(.speaker));
    r.down(r.far);
    try testing.expectEqual(@as(usize, 1), (try rows.audioPick(a, &r.lines, .microphone)).items.len);
}

test "a listing asked before the attach is answered is not acted on: the take waits for the fresh one, and no second block is made" {
    var r: Rig = undefined;
    try r.start(.speaker, .listing);
    defer r.deinit();
    try r.listOnce(r.far, false, null);
    r.serve();
    try testing.expectEqual(@as(usize, 0), test_store.queued(r.far, "session.new_block"));
    try r.listOnce(r.far, true, null);
    r.serve();
    try testing.expectEqual(@as(usize, 0), test_store.queued(r.far, "session.new_block"));
    try testing.expectEqual(@as(usize, 1), test_store.queued(r.far, "session.own_block"));
}

test "a speaker whose block rex closed waits before it looks again, longer each time its stream lasts under 10 s, then lists the session's blocks again and makes one; after a longer stream, or on its host's new connection, it looks at once, and one whose session is gone takes another session's, saying nothing" {
    var r: Rig = undefined;
    try r.start(.speaker, .streaming);
    defer r.deinit();
    for ([_]u32{ 1000, 2000 }) |wait_ms| {
        r.engine.end = .closed;
        r.serve();
        try r.lookedAgain(wait_ms);
        try r.streaming();
    }
    r.clock.ns += 10 * std.time.ns_per_s;
    r.engine.end = .closed;
    r.serve();
    try testing.expectEqual(@as(usize, 3), r.engine.closes);
    try r.attached();
    try r.listed(r.far, false);
    r.serve();
    try testing.expectEqual(@as(usize, 1), test_store.queued(r.far, "session.new_block"));

    const other = api.testId(api.SessionId, 2);
    r.down(r.far);
    r.serve();
    try r.up(r.far, .{ .gen = 2, .session = other, .client = api.testId(api.ClientId, 6) });
    try r.creators(r.far, both);
    r.serve();
    const text = other.text();
    var quoted: [128]u8 = undefined;
    try testing.expectEqual(@as(usize, 1), test_store.sentWith(r.far, try std.fmt.bufPrint(&quoted, "\"session.attach\",\"payload\":{{\"session_id\":\"{s}\"", .{&text})));
    try testing.expectEqual(@as(usize, 0), r.notices());
    try testing.expect(r.lines.isOn(r.far.handle, .speaker));
}

test "an audio block's status is held as rex wrote it, from the status answer and each status_changed, a newer event beating an older answer" {
    var r: Rig = undefined;
    try r.init();
    defer r.deinit();
    try r.ready(r.far, 1);
    try r.listed(r.far, true);
    try testing.expectEqual(@as(usize, 1), test_store.queued(r.far, "com.superlogical.audio.status"));
    const listening = "{\"flavor\":\"microphone\",\"ready\":true,\"backend\":\"pipe_source\",\"device\":\"Rex Microphone\",\"listening\":true}";
    try r.status(listening);
    const id = test_store.pendingId(r.far, "com.superlogical.audio.status").?;
    try r.store.message(r.far, try std.fmt.allocPrint(r.arena.allocator(), "{{\"type\":\"response\",\"id\":\"{d}\",\"seq\":3,\"payload\":{{\"flavor\":\"microphone\",\"ready\":false}}}}", .{id}), 0);
    try testing.expectEqualStrings(listening, r.far.factsOf(r.mic).?.audio);
    const problem = "{\"flavor\":\"microphone\",\"ready\":false,\"problems\":[{\"code\":\"something_new\",\"message\":\"Start the sound server.\"}]}";
    try r.status(problem);
    try testing.expectEqualStrings(problem, r.far.factsOf(r.mic).?.audio);
}

test "a stream whose session leaves the store before its block is listed is closed at once, with no close from rex" {
    var made: Rig = undefined;
    try made.start(.speaker, .listing);
    defer made.deinit();
    try made.listed(made.far, false);
    made.serve();
    try made.answer(made.far, "session.new_block", try std.fmt.allocPrint(made.arena.allocator(), "{{\"block_id\":\"{f}\",\"revision\":1}}", .{made.mic}));
    made.serve();
    try made.answer(made.far, "session.own_block", "{}");
    made.serve();
    try made.answer(made.far, "data.connect", ticket_answer);
    made.serve();
    try testing.expectEqual(@as(usize, 1), made.engine.opens);
    try made.destroySession();
    made.serve();
    try testing.expectEqual(@as(usize, 1), made.engine.closes);
}

test "a host another client removed turns its speaker off with one notice, and an outcome handed over for it ends its line and asks that host nothing" {
    for ([_]Stage{ .attaching, .taking }) |stage| {
        errdefer std.debug.print("{t}\n", .{stage});
        var r: Rig = undefined;
        try r.start(.speaker, stage);
        defer r.deinit();
        try r.answer(r.far, if (stage == .attaching) "session.attach" else "session.own_block", "{}");
        const attaches = test_store.queued(r.far, "session.attach");
        const listings = test_store.queued(r.far, "session.list_blocks");
        const gone = r.far;
        try r.store.removeHost(gone);
        r.lines.forget(gone);
        r.lines.forget(gone);
        try testing.expectEqual(@as(usize, 1), r.notices());
        try testing.expectEqualStrings("far", r.said.items[0].title);
        try testing.expectEqualStrings("Speaker off", r.said.items[0].body);
        try testing.expect(gone.outcomes.items.len > 0);
        for (gone.outcomes.items) |o| r.lines.outcome(gone, o);
        try testing.expectEqual(@as(usize, 0), r.lines.lines.items.len);
        try testing.expectEqual(attaches, test_store.queued(gone, "session.attach"));
        try testing.expectEqual(listings, test_store.queued(gone, "session.list_blocks"));
    }
}
