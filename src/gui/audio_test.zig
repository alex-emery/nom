//! The audio engine's tests: a desk with no devices, each pipeline's bytes and format with an injected source or sink, the speaker's bound, and a stop that leaves the main thread free; a remote host's streams turned on and off through the window, and what closes them; and the leg that streams through a throwaway rex inside a private sound server, which runs only from tools/audio_leg.sh.
const std = @import("std");
const c = @import("gobject.zig").c;
const os = @import("../os.zig");
const audio = @import("audio.zig");
const rex_audio = @import("../rex/audio.zig");
const desk_audio = @import("../desk/audio.zig");
const store_mod = @import("../desk/store.zig");
const endpoint = @import("../rex/endpoint.zig");
const test_rig = @import("test_rig.zig");
const popover_test = @import("popover_test.zig");
const holdsKeyboard = @import("connection_display_test.zig").holdsKeyboard;
const rows = @import("../desk/rows.zig");
const actions = @import("../desk/actions.zig");
const Window = @import("window.zig").Window;
const api = @import("../rex/api.zig");
const test_pointer = @import("test_pointer.zig");
const test_keyboard = @import("test_keyboard.zig");
const keys_display_test = @import("keys_display_test.zig");
const test_data = @import("../rex/test_data.zig");
const test_store = @import("../desk/test_store.zig");

const testing = std.testing;
const a = std.heap.c_allocator;

const Heard = struct {
    bytes: std.atomic.Value(usize) = .init(0),
    reads: std.atomic.Value(usize) = .init(0),
    other_sized: std.atomic.Value(usize) = .init(0),

    fn pcm(self: *Heard) rex_audio.Pcm {
        return .{ .ctx = self, .func = take };
    }

    fn take(ctx: *anyopaque, b: []const u8) void {
        const self: *Heard = @ptrCast(@alignCast(ctx));
        _ = self.bytes.fetchAdd(b.len, .monotonic);
        if (b.len != rex_audio.message_bytes) _ = self.other_sized.fetchAdd(1, .monotonic);
        _ = self.reads.fetchAdd(1, .monotonic);
        c.g_main_context_wakeup(null);
    }
};

fn pushReaches(p: *audio.Pipeline) bool {
    defer p.shared.unlock();
    return p.shared.lock().source != null;
}

test "a desk with no devices starts neither pipeline, and the engine opens no stream for a microphone or a speaker" {
    const none: audio.Devices = .{ .source = null, .sink = null };
    try testing.expectEqual(@as(?*audio.Pipeline, null), audio.Pipeline.start(.microphone, none, null, no_wake));
    try testing.expectEqual(@as(?*audio.Pipeline, null), audio.Pipeline.start(.speaker, none, null, no_wake));
    var store = store_mod.Store.init(a, no_wake);
    defer store.deinit();
    var engine: audio.Audio = undefined;
    engine.init(a, &store, none);
    defer engine.deinit();
    for ([_]rex_audio.Flavor{ .microphone, .speaker }) |flavor| {
        const line: desk_audio.Line = .{ .host = @fromBackingInt(@intCast(1)), .flavor = flavor, .owner = @fromBackingInt(@intCast(1)) };
        try testing.expect(!engine.lines.engine.open(engine.lines.engine.ctx, &line, .{ .unix = "/nonexistent/nom-test.sock" }, @splat(0)));
    }
    try testing.expectEqual(@as(usize, 0), engine.live.items.len);
}

test "the microphone's pipeline hands on its source as S16LE 16 kHz mono: a test tone's fifty 320-sample buffers are fifty reads of 640 bytes, 32,000 in all" {
    var heard: Heard = .{};
    const p = audio.Pipeline.start(.microphone, .{ .source = "audiotestsrc num-buffers=50 samplesperbuffer=320", .sink = null }, heard.pcm(), no_wake) orelse return error.TestNoPipeline;
    defer p.stop();
    const Reached = struct {
        fn all(h: *Heard) bool {
            return h.reads.load(.monotonic) >= 50;
        }
    };
    try test_pointer.spinUntil(&heard, Reached.all);
    try testing.expectEqual(@as(usize, 32_000), heard.bytes.load(.monotonic));
    try testing.expectEqual(@as(usize, 0), heard.other_sized.load(.monotonic));
}

test "the speaker's pipeline plays what rex sends: three of its 8,192-byte reads reach the sink whole as S16LE 48 kHz stereo" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(os.io(), ".", a);
    defer a.free(dir);
    const sink = try std.fmt.allocPrintSentinel(a, "audio/x-raw,format=S16LE,rate=48000,channels=2 ! filesink location={s}/speaker.raw sync=false buffer-mode=unbuffered", .{dir}, 0);
    defer a.free(sink);
    const p = audio.Pipeline.start(.speaker, .{ .source = null, .sink = sink }, null, no_wake) orelse return error.TestNoPipeline;
    try test_pointer.spinUntil(p, pushReaches);
    var read: [8192]u8 = undefined;
    for (&read, 0..) |*b, i| b.* = @truncate(i);
    for (0..3) |_| p.push(&read);
    defer p.stop();
    const Written = struct {
        dir: std.Io.Dir,
        fn reached(self: @This()) bool {
            const st = self.dir.statFile(os.io(), "speaker.raw", .{}) catch return false;
            return st.size >= 3 * 8192;
        }
    };
    try test_pointer.spinUntilTimed(Written{ .dir = tmp.dir }, Written.reached);
    const st = try tmp.dir.statFile(os.io(), "speaker.raw", .{});
    try testing.expectEqual(@as(u64, 3 * 8192), st.size);
}

const Counts = std.enums.EnumArray(rex_audio.Flavor, usize);

pub const Stub = struct {
    win: *Window,
    opens: Counts = .initFill(0),
    closes: Counts = .initFill(0),
    retries: usize = 0,
    end: std.enums.EnumArray(rex_audio.Flavor, ?rex_audio.End) = .initFill(null),
    closed_before_the_host_left: bool = false,
    real: desk_audio.Engine = undefined,
    window_gone: bool = false,
    closed_while_the_window_stood: bool = false,

    pub fn install(self: *Stub) void {
        self.real = self.win.audio.lines.engine;
        self.win.audio.lines.engine = .{ .ctx = self, .open = open, .close = close, .news = news, .grant = grant, .retry = retry };
    }

    pub fn remove(self: *Stub) void {
        if (!self.window_gone) self.win.audio.lines.engine = self.real;
    }

    fn of(ctx: *anyopaque) *Stub {
        return @ptrCast(@alignCast(ctx));
    }

    fn open(ctx: *anyopaque, line: *const desk_audio.Line, _: endpoint.Try, _: [16]u8) bool {
        of(ctx).opens.getPtr(line.flavor).* += 1;
        of(ctx).end.set(line.flavor, null);
        return true;
    }

    fn close(ctx: *anyopaque, line: *const desk_audio.Line) void {
        of(ctx).closes.getPtr(line.flavor).* += 1;
        of(ctx).closed_before_the_host_left = of(ctx).win.store.host(line.host) != null;
        of(ctx).closed_while_the_window_stood = c.gtk_widget_get_realized(@ptrCast(of(ctx).win.window)) != 0;
    }

    fn news(ctx: *anyopaque, line: *const desk_audio.Line) rex_audio.News {
        return .{ .ended = of(ctx).end.get(line.flavor) };
    }

    fn grant(_: *anyopaque, _: *const desk_audio.Line, _: ?[16]u8) void {}

    fn retry(ctx: *anyopaque, _: *const desk_audio.Line) void {
        of(ctx).retries += 1;
    }

    fn closed(self: *Stub, flavor: rex_audio.Flavor, n: usize) !void {
        try test_pointer.spinUntil(Reached{ .counts = &self.closes, .flavor = flavor, .n = n }, Reached.reached);
    }

    fn opened(self: *Stub, flavor: rex_audio.Flavor, n: usize) !void {
        try test_pointer.spinUntil(Reached{ .counts = &self.opens, .flavor = flavor, .n = n }, Reached.reached);
    }

    const Reached = struct {
        counts: *const Counts,
        flavor: rex_audio.Flavor,
        n: usize,
        fn reached(s: @This()) bool {
            return s.counts.get(s.flavor) == s.n;
        }
    };
};

fn offersAudio(h: *store_mod.Host) bool {
    return test_rig.upAndSynced(h) and h.audio_flavors != null and h.sessions.items.len > 0;
}

fn untilQuiet(rig: *test_rig.Rig) !void {
    const Quiet = struct {
        fn reached(r: *test_rig.Rig) bool {
            for (r.store.hosts.items) |each| if (each.pending.count() != 0) return false;
            return true;
        }
    };
    try test_pointer.spinUntil(rig, Quiet.reached);
}

fn pickAudio(rig: *test_rig.Rig, pointer: test_pointer.Pointer, h: *store_mod.Host, label: []const u8) !void {
    try untilQuiet(rig);
    rig.win.?.refresh();
    try popover_test.pickFromRow(rig, pointer, rows.hostKey(h), label);
}

const flavors = std.enums.values(rex_audio.Flavor);

const session_items = [_]struct { words: []const u8, chip: []const u8, on: bool }{
    .{ .words = "Microphone…", .chip = "Microphone", .on = true },
    .{ .words = "Speaker…", .chip = "Speaker", .on = false },
};

fn pickEach(rig: *test_rig.Rig, pointer: test_pointer.Pointer, h: *store_mod.Host) !void {
    for ([_][]const u8{ "Microphone", "Speaker" }) |label| try pickAudio(rig, pointer, h, label);
}

fn noticeOf(win: *Window, host: store_mod.HostHandle, flavor: rex_audio.Flavor) ?[]const u8 {
    const toast = test_rig.toastOf(win, .{ .audio = .{ .host = host, .flavor = flavor } }) orelse return null;
    return toast.body;
}

fn expectNoNotice(win: *Window, host: store_mod.HostHandle) !void {
    for (flavors) |flavor| try testing.expectEqualDeep(@as(?[]const u8, null), noticeOf(win, host, flavor));
}

test "a remote host's menu turns its microphone and its speaker on and off by a real press; with the toolbar above the session button's menu lists both, ticked while one is on, once a host offers them, and each opens its list of hosts; Disconnect Host…, Remove Host… and quitting close both streams at once and say nothing, and neither a reconnect nor nom's next start opens one" {
    test_rig.Rig.removePrefs();
    defer test_rig.Rig.removePrefs();
    {
        const rig = try test_rig.Rig.openWith("", .{});
        defer rig.close();
        const win = rig.win.?;
        const pointer = try test_pointer.Pointer.start(win.window);
        defer pointer.stop();
        var stub: Stub = .{ .win = win };
        stub.install();
        defer stub.remove();
        _ = try rig.newSession();
        try rig.apply(popover_test.above);
        try popover_test.openSessionMenu(rig, pointer);
        for (session_items) |item| try testing.expect(test_rig.find(win.popovers.menu, .{ .item = item.words }) == null);
        win.popovers.close(.menu);
        try rig.apply("");
        const h = try rig.second();
        _ = try rig.sessionOn(h, "audio");
        try test_pointer.spinUntil(h, offersAudio);

        try pickAudio(rig, pointer, h, "Microphone");
        try stub.opened(.microphone, 1);
        try rig.apply(popover_test.above);
        for (session_items) |item| {
            try popover_test.openSessionMenu(rig, pointer);
            var on: c.gboolean = undefined;
            c.g_object_get(@ptrCast(test_rig.find(win.popovers.menu, .{ .item = item.words }) orelse return error.TestNoItem), "active", &on, @as(?*anyopaque, null));
            try testing.expectEqual(item.on, on != 0);
            win.popovers.close(.menu);
            try popover_test.pickFromSession(rig, pointer, item.words);
            try testing.expectEqualStrings(item.chip, std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
            win.palette.close();
        }
        try rig.apply("");
        try pickAudio(rig, pointer, h, "Speaker");
        try stub.opened(.speaker, 1);
        try pickEach(rig, pointer, h);
        for (flavors) |flavor| try testing.expectEqual(@as(usize, 1), stub.closes.get(flavor));

        try pickEach(rig, pointer, h);
        for (flavors) |flavor| try stub.opened(flavor, 2);
        try pickAudio(rig, pointer, h, "Disconnect Host…");
        for (flavors) |flavor| try testing.expectEqual(@as(usize, 2), stub.closes.get(flavor));
        try expectNoNotice(win, h.handle);
        win.run(.{ .action = .host_connect, .host = "two" });
        try test_pointer.spinUntil(h, offersAudio);
        for (flavors) |flavor| try testing.expectEqual(@as(usize, 2), stub.opens.get(flavor));

        try pickEach(rig, pointer, h);
        for (flavors) |flavor| try stub.opened(flavor, 3);
        const removed = h.handle;
        try pickAudio(rig, pointer, h, "Remove Host…");
        const Asked = struct {
            fn reached(w: *Window) bool {
                return c.adw_application_window_get_visible_dialog(@ptrCast(w.window)) != null;
            }
        };
        try test_pointer.spinUntil(win, Asked.reached);
        const dialog: *c.GtkWidget = @ptrCast(@alignCast(c.adw_application_window_get_visible_dialog(@ptrCast(win.window)).?));
        try test_rig.clickButton(pointer, test_rig.find(dialog, .{ .button = "Remove" }).?);
        for (flavors) |flavor| try stub.closed(flavor, 3);
        try testing.expect(stub.closed_before_the_host_left);
        const Gone = struct {
            fn reached(r: *test_rig.Rig) bool {
                return r.hostNamed("two") == null;
            }
        };
        try test_pointer.spinUntil(rig, Gone.reached);
        win.pump();
        try expectNoNotice(win, removed);

        const again = try rig.second();
        try test_pointer.spinUntil(again, offersAudio);
        for (flavors) |flavor| {
            _ = win.audio.lines.turn(again.handle, flavor, true);
            try stub.opened(flavor, 4);
        }
        rig.closeWindow();
        stub.window_gone = true;
        for (flavors) |flavor| try testing.expectEqual(@as(usize, 4), stub.closes.get(flavor));
        try testing.expect(stub.closed_while_the_window_stood);
    }

    const rig = try test_rig.Rig.openWith("", .{ .fresh_prefs = false, .keep_sessions = true });
    defer rig.close();
    const h = try rig.second();
    try test_pointer.spinUntil(h, offersAudio);
    try untilQuiet(rig);
    for (flavors) |flavor| try testing.expectEqual(@as(?bool, false), rig.win.?.audio.lines.item(h, flavor));
    try testing.expectEqual(@as(usize, 0), rig.win.?.audio.lines.lines.items.len);
}

fn rexSaysOpen(win: *Window, h: *store_mod.Host, flavor: rex_audio.Flavor) !void {
    const line = win.audio.lines.find(h.handle, flavor).?;
    const said = try std.fmt.allocPrint(a, "{{\"type\":\"event\",\"seq\":{d},\"payload\":{{\"type\":\"session_event\",\"payload\":{{\"session_id\":\"{f}\",\"event\":{{\"type\":\"block_event\",\"payload\":{{\"block_id\":\"{f}\",\"creator_name\":\"{s}\",\"name\":\"status_changed\",\"payload\":{{\"flavor\":\"{t}\",\"ready\":true,\"source\":{{\"client_id\":\"{f}\",\"streaming\":true}}}}}}}}}}}}}}", .{ h.list_seq + 1_000_000, line.session.?, line.block.?, api.audio_creator, flavor, h.client_id.? });
    defer a.free(said);
    try win.store.message(h, said, 0);
    win.pump();
}

test "Microphone on shows once rex says the stream is open; a remote session's last tab closed, or exit in its last shell, closes the streams into it at once: the speaker comes back with Undo Close, as it does by itself after its wait once rex closed its block, and says nothing, and the microphone stays off and says so, as it does for a sleep; nom.log says why each ended" {
    const rig = try test_rig.Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    var stub: Stub = .{ .win = win };
    stub.install();
    defer stub.remove();
    const h = try rig.second();
    const sid = try rig.sessionOn(h, "audio");
    try test_pointer.spinUntil(h, offersAudio);
    try rig.showDrawn(h, sid);
    for (flavors) |flavor| {
        _ = win.audio.lines.turn(h.handle, flavor, true);
        try stub.opened(flavor, 1);
    }
    try expectNoNotice(win, h.handle);
    for (flavors) |flavor| try rexSaysOpen(win, h, flavor);
    try testing.expectEqualDeep(@as(?[]const u8, "Microphone on"), noticeOf(win, h.handle, .microphone));
    try testing.expectEqualDeep(@as(?[]const u8, null), noticeOf(win, h.handle, .speaker));

    win.run(.{ .action = .tab_close });
    for (flavors) |flavor| try stub.closed(flavor, 1);
    try testing.expectEqualDeep(@as(?[]const u8, "Microphone off"), noticeOf(win, h.handle, .microphone));
    try testing.expectEqualDeep(@as(?[]const u8, null), noticeOf(win, h.handle, .speaker));
    try testing.expect(try test_rig.logHas("audio-ended flavor=microphone why=session_gone on=false"));
    try testing.expect(try test_rig.logHas("audio-ended flavor=speaker why=session_gone on=true"));
    win.run(.{ .action = .undo_close });
    try stub.opened(.speaker, 2);
    try rig.showDrawn(h, sid);
    try testing.expectEqual(@as(usize, 1), stub.opens.get(.microphone));
    try untilQuiet(rig);
    stub.end.set(.speaker, .closed);
    win.pump();
    try stub.opened(.speaker, 3);
    try testing.expect(try test_rig.logHas("audio-ended flavor=speaker why=closed on=true"));

    _ = win.audio.lines.turn(h.handle, .microphone, true);
    try testing.expectEqualDeep(@as(?[]const u8, null), noticeOf(win, h.handle, .microphone));
    try stub.opened(.microphone, 2);
    Window.sleeping(win);
    try testing.expectEqual(@as(usize, 2), stub.closes.get(.microphone));
    try testing.expectEqual(@as(usize, 2), stub.closes.get(.speaker));
    try testing.expectEqualDeep(@as(?[]const u8, "Microphone off"), noticeOf(win, h.handle, .microphone));
    try testing.expect(try test_rig.logHas("audio-ended flavor=microphone why=asleep on=false"));
    try untilQuiet(rig);
    _ = win.audio.lines.turn(h.handle, .microphone, true);
    try stub.opened(.microphone, 3);
    Window.woke(win, true);
    try testing.expectEqual(@as(usize, 3), stub.closes.get(.microphone));
    try testing.expectEqual(@as(usize, 2), stub.closes.get(.speaker));

    try untilQuiet(rig);
    _ = win.audio.lines.turn(h.handle, .microphone, true);
    try stub.opened(.microphone, 4);
    try rig.keyboard().typeText("exit");
    try rig.keyboard().press("return");
    try stub.closed(.speaker, 3);
    try stub.closed(.microphone, 4);
    try testing.expectEqualDeep(@as(?[]const u8, "Microphone off"), noticeOf(win, h.handle, .microphone));
}

fn setDoubleClick(ms: c_int) void {
    c.g_object_set(c.gtk_settings_get_default(), "gtk-double-click-time", ms, @as(?*anyopaque, null));
}

fn typesInPalette(win: *Window) bool {
    return win.palette.open and holdsKeyboard(win, win.palette.root);
}

fn openList(rig: *test_rig.Rig, action: actions.Action) !void {
    const win = rig.win.?;
    const Settled = struct {
        fn reached(w: *Window) bool {
            return typesInPalette(w) and !isSettling(w);
        }
    };
    win.run(.{ .action = action });
    try test_pointer.spinUntil(win, Settled.reached);
}

fn typeCommand(rig: *test_rig.Rig, title: [:0]const u8) !void {
    const win = rig.win.?;
    win.run(.{ .action = .palette_toggle });
    try test_pointer.spinUntil(win, typesInPalette);
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), title.ptr);
    try testing.expectEqualStrings(title, win.palette.items[win.palette.shown[win.palette.selected().?]].title);
}

fn isSettling(win: *Window) bool {
    return win.palette.settling != 0;
}

fn highlighted(win: *Window) *c.GtkWidget {
    return @ptrCast(c.gtk_list_box_get_selected_row(@ptrCast(win.palette.list)).?);
}

fn afterKey(rig: *test_rig.Rig, heard: *keys_display_test.Watch, chord: []const u8) !void {
    try rig.keyboard().press(chord);
    try heard.hear(test_keyboard.code(chord) + 8, 1);
}

fn dismissList(rig: *test_rig.Rig) !void {
    try rig.keyboard().press("escape");
    try rig.until(.{ .palette = .{ .win = rig.win.?, .open = false } });
}

fn bindKeys(win: *Window, h: *store_mod.Host, text: []const u8) !void {
    win.store.alloc.free(h.keymap_text);
    h.keymap_text = try win.store.alloc.dupe(u8, text);
    h.keymap_gen +%= 1;
    win.refresh();
}

fn listsMicrophone(win: *Window) bool {
    for (win.palette.items) |item| if (std.mem.eql(u8, item.title, "Microphone…")) return true;
    return false;
}

test "Microphone… and Speaker… open Choose a host… with the sidebar shown or hidden, and that turns nothing on, a host named by a key's arguments or not; Return turns on the highlighted host's own, or a ticked one's off, one that ended with the list open included; with no host to list nothing opens, and a remote performer and an action's client_actions are refused" {
    const rig = try test_rig.Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    var stub: Stub = .{ .win = win };
    stub.install();
    defer stub.remove();
    try rig.until(.{ .hosts_read = rig.host() });
    win.run(.{ .action = .microphone });
    try testing.expect(!win.palette.open);
    setDoubleClick(1);
    defer c.gtk_settings_reset_property(c.gtk_settings_get_default(), "gtk-double-click-time");
    const h = try rig.second();
    const sid = try rig.sessionOn(h, "audio");
    try test_pointer.spinUntil(h, offersAudio);
    try rig.showDrawn(h, sid);
    try untilQuiet(rig);

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const Command = struct { action: actions.Action, name: []const u8, chip: []const u8, flavor: rex_audio.Flavor };
    for ([_]Command{
        .{ .action = .microphone, .name = "client.host.microphone", .chip = "Microphone", .flavor = .microphone },
        .{ .action = .speaker, .name = "client.host.speaker", .chip = "Speaker", .flavor = .speaker },
    }) |command| {
        errdefer std.debug.print("{s}\n", .{command.name});
        const refused = win.perform(h, .{ .call_id = "x", .action = command.name }, arena.allocator()) orelse return error.TestNotRefused;
        try testing.expectEqualStrings("refused", refused[0]);
        win.queued(h, try std.fmt.allocPrint(arena.allocator(), "{{\"client_actions\":[{{\"action\":\"{s}\",\"args\":{{\"host\":\"two\"}}}}]}}", .{command.name}));
        try testing.expect(!win.palette.open);

        win.run(.{ .action = command.action, .host = "two" });
        try testing.expect(win.palette.open);
        try testing.expectEqualStrings(command.chip, std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
        try testing.expectEqualStrings("Choose a host…", win.palette.opts.placeholder);
        try testing.expectEqual(@as(usize, 1), win.palette.items.len);
        try testing.expectEqualStrings("two", win.palette.items[0].title);
        try testing.expect(!win.palette.ticks[0]);
        try untilQuiet(rig);
        try testing.expect(!win.audio.lines.isOn(h.handle, command.flavor));
        try rig.keyboard().press("escape");
        try rig.until(.{ .palette = .{ .win = win, .open = false } });
        try testing.expect(!win.audio.lines.isOn(h.handle, command.flavor));

        for (1..3) |time| {
            win.run(.{ .action = .sidebar_toggle });
            try openList(rig, command.action);
            try rig.keyboard().press("return");
            try stub.opened(command.flavor, time);
            try openList(rig, command.action);
            try testing.expect(win.palette.ticks[0]);
            try rig.keyboard().press("return");
            try stub.closed(command.flavor, time);
            try untilQuiet(rig);
        }
    }

    try openList(rig, .microphone);
    try rig.keyboard().press("return");
    try stub.opened(.microphone, 3);
    try openList(rig, .microphone);
    Window.sleeping(win);
    try untilQuiet(rig);
    try rig.keyboard().press("return");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try untilQuiet(rig);
    try testing.expect(!win.audio.lines.isOn(h.handle, .microphone));
    try testing.expectEqual(@as(usize, 3), stub.opens.get(.microphone));

    var heard: keys_display_test.Watch = .{ .window = win.window };
    heard.start(win);
    defer heard.stop();
    const enter = test_keyboard.code("return") + 8;
    try typeCommand(rig, "Microphone…");
    try rig.keyboard().hold("return");
    heard.hear(enter, 4) catch |err| {
        rig.keyboard().lift("return") catch {};
        return err;
    };
    try rig.keyboard().lift("return");
    try testing.expect(win.palette.open);
    try testing.expect(!isSettling(win));
    try testing.expect(!win.audio.lines.isOn(h.handle, .microphone));
    try dismissList(rig);

    setDoubleClick(60_000);
    try typeCommand(rig, "Microphone…");
    try rig.keyboard().press("return");
    try rig.keyboard().press("return");
    try afterKey(rig, &heard, "home");
    try testing.expect(win.palette.open);
    try testing.expect(isSettling(win));
    try testing.expect(!win.audio.lines.isOn(h.handle, .microphone));
    try dismissList(rig);

    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try typeCommand(rig, "Microphone…");
    try pointer.click(highlighted(win));
    try test_pointer.spinUntil(win, isSettling);
    try pointer.steadyOn(highlighted(win));
    try pointer.press();
    try afterKey(rig, &heard, "home");
    win.palette.settle();
    try pointer.release();
    try afterKey(rig, &heard, "home");
    try testing.expect(win.palette.open);
    try testing.expect(!win.audio.lines.isOn(h.handle, .microphone));
    try dismissList(rig);
    try testing.expectEqual(@as(usize, 3), stub.opens.get(.microphone));
}

test "a remote host's keymap reaches neither Microphone… nor Speaker… by a bare key, a mode's key or an action it names as nom's: what is typed after goes on to its shell; the palette its own key or its queued action opens leaves both out, on the way back from Go to Directory too, and nom's own chord lists them; this computer's init.lua may open one with a key" {
    const rig = try test_rig.Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    var stub: Stub = .{ .win = win };
    stub.install();
    defer stub.remove();
    _ = try rig.newSession();
    const own_session = win.place.session.?;
    const h = try rig.second();
    const sid = try rig.sessionOn(h, "audio");
    try test_pointer.spinUntil(h, offersAudio);
    try rig.showDrawn(h, sid);
    try untilQuiet(rig);
    const keyboard = rig.keyboard();
    var heard: keys_display_test.Watch = .{ .window = win.window };
    heard.start(win);
    defer heard.stop();

    const answer =
        \\{"bindings":[{"keys":["l"],"action":"client.host.microphone","source":"init.lua:1"},
        \\{"keys":["f6"],"action":"client.mode.enter","args":{"name":"nomtest"},"source":"init.lua:2"},
        \\{"keys":["m"],"action":"client.host.microphone","mode":"nomtest","source":"init.lua:3"},
        \\{"keys":["p"],"action":"client.palette.toggle","source":"init.lua:4"},
        \\{"keys":["ctrl+shift+p"],"action":"client.palette.toggle","source":"nom-defaults"}],
        \\"modes":[{"name":"nomtest"}],
        \\"actions":[{"name":"client.host.microphone","title":"Dev Layout"}]}
    ;
    try bindKeys(win, h, answer);
    for ([_][]const u8{ "l", "f6", "m", "return" }) |key| {
        errdefer std.debug.print("{s}\n", .{key});
        try afterKey(rig, &heard, key);
        try testing.expect(!win.palette.open);
    }
    try test_rig.waitScreen(rig.findPane(sid, null, false).?, "lm");

    win.presses.reset();
    for ([_][]const u8{ "p", "ctrl+shift+p" }, [_]bool{ false, true }) |chord, lists| {
        errdefer std.debug.print("{s}\n", .{chord});
        try keyboard.press(chord);
        try test_pointer.spinUntil(win, typesInPalette);
        try testing.expectEqual(lists, listsMicrophone(win));
        for (win.palette.items) |item| try testing.expect(!std.mem.eql(u8, item.title, "Dev Layout"));
        for ([_][:0]const u8{ "Change Session…", "Go to Directory…" }) |command| {
            errdefer std.debug.print("{s}\n", .{command});
            c.gtk_editable_set_text(@ptrCast(win.palette.entry), command.ptr);
            try afterKey(rig, &heard, "return");
            try testing.expect(win.palette.open);
            try testing.expect(win.palette.asking != .actions);
            while (win.palette.asking != .actions) {
                try test_pointer.spinUntil(win, foldersListed);
                try afterKey(rig, &heard, "backspace");
            }
            try testing.expectEqual(lists, listsMicrophone(win));
        }
        try dismissList(rig);
    }
    win.queued(h, "{\"client_actions\":[{\"action\":\"client.shortcuts.edit\"}]}");
    try testing.expect(!win.palette.open);
    for ([_]*store_mod.Host{ h, rig.host() }, [_]bool{ false, true }) |from, lists| {
        win.queued(from, "{\"client_actions\":[{\"action\":\"client.palette.toggle\"}]}");
        try testing.expect(win.palette.open);
        try testing.expectEqual(lists, listsMicrophone(win));
        try test_pointer.spinUntil(win, typesInPalette);
        try dismissList(rig);
    }

    try rig.showDrawn(rig.host(), own_session);
    try bindKeys(win, rig.host(), answer);
    try afterKey(rig, &heard, "l");
    try testing.expect(win.palette.open);
    try testing.expectEqualStrings("Microphone", std.mem.span(c.gtk_label_get_text(@ptrCast(win.palette.chip))));
    try testing.expectEqual(@as(usize, 0), stub.opens.get(.microphone));
}

fn foldersListed(win: *Window) bool {
    return win.folder == null or win.folder.?.owner == null;
}

const no_wake: @import("../rex/host.zig").Wake = .{ .func = test_data.noWake };
const main_wake: @import("../rex/host.zig").Wake = .{ .func = Leg.wake };

const Woken = struct {
    count: std.atomic.Value(usize) = .init(0),

    fn wake(ctx: ?*anyopaque) void {
        const self: *Woken = @ptrCast(@alignCast(ctx.?));
        _ = self.count.fetchAdd(1, .monotonic);
        c.g_main_context_wakeup(null);
    }

    fn woke(self: *Woken) bool {
        return self.count.load(.monotonic) > 0;
    }
};

const failing: audio.Devices = .{ .source = "filesrc location=/nonexistent/nom-audio-test.raw", .sink = null };

test "a pipeline that fails here, its source unable to open or come to its end, says so and wakes the store, and the engine ends its stream as unavailable; and the engine hands a retry and a granted ticket on to a speaker's open stream" {
    var woken: Woken = .{};
    const p = audio.Pipeline.start(.microphone, failing, null, .{ .ctx = &woken, .func = Woken.wake }) orelse return error.TestNoPipeline;
    defer p.stop();
    try test_pointer.spinUntil(&woken, Woken.woke);
    try testing.expect(p.hasFailed());
    var ended_woken: Woken = .{};
    const ended = audio.Pipeline.start(.microphone, .{ .source = "audiotestsrc num-buffers=1", .sink = null }, null, .{ .ctx = &ended_woken, .func = Woken.wake }) orelse return error.TestNoPipeline;
    defer ended.stop();
    try test_pointer.spinUntil(&ended_woken, Woken.woke);
    try testing.expect(ended.hasFailed());
    var store = store_mod.Store.init(a, main_wake);
    defer store.deinit();
    var engine: audio.Audio = undefined;
    engine.init(a, &store, failing);
    defer engine.deinit();
    const line: desk_audio.Line = .{ .host = @fromBackingInt(@intCast(1)), .flavor = .microphone, .owner = @fromBackingInt(@intCast(1)) };
    try testing.expect(engine.lines.engine.open(engine.lines.engine.ctx, &line, .{ .unix = "/nonexistent/nom-test.sock" }, @splat(0)));
    const Ended = struct {
        engine: *audio.Audio,
        line: *const desk_audio.Line,
        fn unavailable(self: @This()) bool {
            return self.engine.lines.engine.news(self.engine.lines.engine.ctx, self.line).ended == .failed_here;
        }
    };
    try test_pointer.spinUntil(Ended{ .engine = &engine, .line = &line }, Ended.unavailable);
    engine.lines.engine.close(engine.lines.engine.ctx, &line);
    try testing.expectEqual(@as(usize, 0), engine.live.items.len);

    store.waits_ms = &.{60_000};
    var working: audio.Audio = undefined;
    working.init(a, &store, .{ .source = null, .sink = "fakesink" });
    defer working.deinit();
    const speaker: desk_audio.Line = .{ .host = line.host, .flavor = .speaker, .owner = line.owner };
    try testing.expect(working.lines.engine.open(working.lines.engine.ctx, &speaker, .{ .unix = "/nonexistent/nom-test.sock" }, @splat(0)));
    defer working.lines.engine.close(working.lines.engine.ctx, &speaker);
    const Said = struct {
        engine: *audio.Audio,
        line: *const desk_audio.Line,
        fn dropped(self: @This()) bool {
            return self.engine.lines.engine.news(self.engine.lines.engine.ctx, self.line).dropped;
        }
        fn asked(self: @This()) bool {
            return self.engine.lines.engine.news(self.engine.lines.engine.ctx, self.line).wants_ticket;
        }
    };
    const said: Said = .{ .engine = &working, .line = &speaker };
    try test_pointer.spinUntil(said, Said.dropped);
    working.lines.engine.retry(working.lines.engine.ctx, &speaker);
    try test_pointer.spinUntil(said, Said.asked);
    working.lines.engine.grant(working.lines.engine.ctx, &speaker, @splat(3));
    try test_pointer.spinUntil(said, Said.dropped);
}

fn finalized(data: c.gpointer, _: ?*c.GObject) callconv(.c) void {
    const gone: *std.atomic.Value(bool) = @ptrCast(@alignCast(data));
    gone.store(true, .release);
    c.g_main_context_wakeup(null);
}

fn isGone(gone: *std.atomic.Value(bool)) bool {
    return gone.load(.acquire);
}

fn isRunning(p: *audio.Pipeline) bool {
    defer p.shared.unlock();
    return p.shared.lock().element != null;
}

test "a microphone turned off leaves nothing that captures: its pipeline is gone, not only muted, and one turned off before its pipeline is built never opens its source" {
    var store = store_mod.Store.init(a, main_wake);
    defer store.deinit();
    var engine: audio.Audio = undefined;
    engine.init(a, &store, .{ .source = "audiotestsrc is-live=true samplesperbuffer=320", .sink = null });
    defer engine.deinit();
    const line: desk_audio.Line = .{ .host = @fromBackingInt(@intCast(1)), .flavor = .microphone, .owner = @fromBackingInt(@intCast(1)) };
    try testing.expect(engine.lines.engine.open(engine.lines.engine.ctx, &line, .{ .unix = "/nonexistent/nom-test.sock" }, @splat(0)));
    const pipeline = engine.live.items[0].pipeline;
    try test_pointer.spinUntil(pipeline, isRunning);
    var gone: std.atomic.Value(bool) = .init(false);
    {
        defer pipeline.shared.unlock();
        c.g_object_weak_ref(@ptrCast(pipeline.shared.lock().element.?), &finalized, &gone);
    }
    engine.lines.engine.close(engine.lines.engine.ctx, &line);
    try test_pointer.spinUntil(&gone, isGone);

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(os.io(), ".", a);
    defer a.free(dir);
    const source = try std.fmt.allocPrintSentinel(a, "audiotestsrc is-live=true ! tee name=t ! queue ! filesink location={s}/heard.raw t. ! queue", .{dir}, 0);
    defer a.free(source);
    for ([_]bool{ true, false }) |off_first| {
        const p = audio.Pipeline.make(.microphone, .{ .source = source, .sink = null }, null, no_wake) orelse return error.TestNoPipeline;
        if (off_first) p.stop();
        p.build();
        try testing.expectEqual(off_first, if (tmp.dir.statFile(os.io(), "heard.raw", .{})) |_| false else |_| true);
        if (!off_first) p.stop();
    }
}

test "the speaker's pipeline holds about half a second, past it no more than the read that came last: what rex sends faster than the sink plays is dropped" {
    const p = audio.Pipeline.start(.speaker, .{ .source = null, .sink = "fakesink sync=true" }, null, no_wake) orelse return error.TestNoPipeline;
    defer p.stop();
    try test_pointer.spinUntil(p, pushReaches);
    const read: [8192]u8 = @splat(0);
    for (0..48) |_| p.push(&read);
    var level: u64 = 0;
    {
        const shared = p.shared.lock();
        defer p.shared.unlock();
        c.g_object_get(@ptrCast(shared.source.?), "current-level-bytes", &level, @as(?*anyopaque, null));
    }
    try testing.expect(level <= rex_audio.Flavor.speaker.format().bytesPerSecond() / 2 + read.len);
}

test "turning a stream off returns at once while its thread is stuck in a send rex doesn't read: the stop runs off the main thread" {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var server = try address.listen(os.io(), .{});
    defer server.socket.close(os.io());
    const small: c_int = 4096;
    try std.posix.setsockopt(server.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.RCVBUF, std.mem.asBytes(&small));
    var store = store_mod.Store.init(a, main_wake);
    defer store.deinit();
    var engine: audio.Audio = undefined;
    engine.init(a, &store, .{ .source = "audiotestsrc samplesperbuffer=320 ! identity sleep-time=100", .sink = null });
    defer engine.deinit();
    const line: desk_audio.Line = .{ .host = @fromBackingInt(@intCast(1)), .flavor = .microphone, .owner = @fromBackingInt(@intCast(1)) };
    try testing.expect(engine.lines.engine.open(engine.lines.engine.ctx, &line, .{ .tcp = .{ .host = "127.0.0.1", .port = server.socket.address.getPort(), .tls = false } }, @splat(1)));
    var rex_side = try server.accept(os.io());
    defer rex_side.close(os.io());
    var buf: [4096]u8 = undefined;
    const request = try test_data.readRequest(rex_side.socket.handle, &buf);
    try test_data.welcomeData(a, rex_side.socket.handle, request, rex_audio.Flavor.microphone.subprotocol());
    const Stuck = struct {
        stream: *rex_audio.Stream,
        last: u64 = 0,
        since: u64 = 0,

        fn reached(self: *@This()) bool {
            const sent = self.stream.sent.load(.monotonic);
            const now = os.monotonicMs();
            if (sent == 0 or sent != self.last) {
                self.last = sent;
                self.since = now;
                return false;
            }
            return now - self.since >= 300;
        }
    };
    var stuck: Stuck = .{ .stream = engine.live.items[0].stream };
    try test_pointer.spinUntilTimed(&stuck, Stuck.reached);
    try testing.expect(!engine.live.items[0].pipeline.hasFailed());
    const before = os.monotonicMs();
    engine.lines.engine.close(engine.lines.engine.ctx, &line);
    try testing.expect(os.monotonicMs() - before < 1000);
}

const Leg = struct {
    store: store_mod.Store = undefined,
    engine: audio.Audio = undefined,
    host: *store_mod.Host = undefined,
    dir: []const u8,

    fn wake(_: ?*anyopaque) void {
        c.g_main_context_wakeup(null);
    }

    fn pumpUntil(self: *Leg, ms: u32, comptime reached: fn (*Leg) bool) !void {
        const tick = c.g_timeout_add(20, &test_pointer.keep, null);
        defer _ = c.g_source_remove(tick);
        const by = os.monotonicMs() + ms;
        while (true) {
            self.store.pump();
            test_store.serve(&self.store, &self.engine.lines);
            if (reached(self)) return;
            if (os.monotonicMs() > by) return error.TestHung;
            _ = c.g_main_context_iteration(null, 1);
        }
    }

    fn sentBytes(self: *Leg) u64 {
        const s = self.engine.stream(self.host.handle, .microphone) orelse return 0;
        return s.sent.load(.monotonic);
    }

    fn heardBytes(self: *Leg) u64 {
        const s = self.engine.stream(self.host.handle, .speaker) orelse return 0;
        return s.received.load(.monotonic);
    }

    fn ready(self: *Leg) bool {
        if (!self.host.isUp() or self.host.audio_flavors == null) return false;
        for (self.host.sessions.items) |s| if (std.mem.eql(u8, s.label, "audio")) {
            if (self.host.joined) |j| if (j.eql(s.id)) return true;
            if (self.host.attached == null or !self.host.attached.?.eql(s.id)) self.host.attach(s.id);
            return false;
        };
        return false;
    }

    fn micStreaming(self: *Leg) bool {
        return self.sentBytes() >= 3 * rex_audio.Flavor.microphone.format().bytesPerSecond();
    }

    fn speakerHeard(self: *Leg) bool {
        return self.heardBytes() >= 3 * rex_audio.Flavor.speaker.format().bytesPerSecond();
    }

    fn speakerOpen(self: *Leg) bool {
        return self.engine.stream(self.host.handle, .speaker) != null;
    }

    fn quiet(self: *Leg) bool {
        return self.engine.lines.lines.items.len == 0;
    }
};

fn hostSide(name: [:0]const u8) !c.GPid {
    const cmd = os.getenv(name) orelse return error.TestNoHostCommand;
    var argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", cmd, null };
    var pid: c.GPid = 0;
    if (c.g_spawn_async(null, @ptrCast(&argv), null, c.G_SPAWN_DO_NOT_REAP_CHILD, null, null, &pid, null) == 0) return error.TestNoHostCommand;
    std.debug.print("audio leg: {s} pid {d}\n", .{ name, pid });
    return pid;
}

fn stopHostSide(pid: c.GPid) void {
    _ = std.c.kill(pid, std.c.SIG.INT);
    var status: c_int = 0;
    _ = std.c.waitpid(pid, &status, 0);
    c.g_spawn_close_pid(pid);
}

fn confined(dir: []const u8) bool {
    const work = std.fs.path.dirname(dir) orelse return false;
    const runtime = std.mem.span(os.getenv("XDG_RUNTIME_DIR") orelse return false);
    const pulse = std.mem.span(os.getenv("PULSE_SERVER") orelse return false);
    if (!std.mem.startsWith(u8, runtime, work)) return false;
    if (!std.mem.startsWith(u8, pulse, "unix:") or !std.mem.startsWith(u8, pulse["unix:".len..], work)) return false;
    return c.g_file_test("/dev/snd", c.G_FILE_TEST_EXISTS) == 0;
}

fn sizeOf(path: []const u8) u64 {
    const st = std.Io.Dir.cwd().statFile(os.io(), path, .{}) catch return 0;
    return st.size;
}

test "audio leg: a test tone streams to a throwaway rex's microphone block, past a ping rex answers, and its speaker block plays into a file, inside a private sound server" {
    const rex_text = std.mem.span(os.getenv("NOM_AUDIO_LEG_REX") orelse return error.SkipZigTest);
    var leg: Leg = .{ .dir = std.mem.span(os.getenv("NOM_AUDIO_LEG_DIR") orelse return error.TestNoDir) };
    if (!confined(leg.dir)) return error.TestNotConfined;
    leg.store = store_mod.Store.init(a, .{ .func = Leg.wake });
    defer leg.store.deinit();
    _ = try leg.store.addHost("own", "", &.{.{ .unix = "/nonexistent/nom-audio-leg.sock" }}, .{});
    leg.host = try leg.store.addHost("leg", "host:audio-leg", (try endpoint.parse(rex_text)).tries(), .{});
    const speaker_path = try std.fmt.allocPrint(a, "{s}/speaker.raw", .{leg.dir});
    defer a.free(speaker_path);
    const mic_path = try std.fmt.allocPrint(a, "{s}/mic.raw", .{leg.dir});
    defer a.free(mic_path);
    const sink = try std.fmt.allocPrintSentinel(a, "audio/x-raw,format=S16LE,rate=48000,channels=2 ! filesink location={s} sync=false buffer-mode=unbuffered", .{speaker_path}, 0);
    defer a.free(sink);
    leg.engine.init(a, &leg.store, .{ .source = "audiotestsrc is-live=true wave=sine freq=440 samplesperbuffer=320", .sink = sink });
    defer leg.engine.deinit();
    try leg.pumpUntil(10_000, Leg.ready);

    try testing.expectEqual(desk_audio.Offer.offered, leg.engine.lines.turn(leg.host.handle, .microphone, true));
    const recorder = try hostSide("NOM_AUDIO_LEG_MIC_HOST");
    var recording = true;
    defer if (recording) stopHostSide(recorder);
    try leg.pumpUntil(10_000, Leg.micStreaming);
    const Pinged = struct {
        var from: u64 = 0;
        fn reached(l: *Leg) bool {
            return l.sentBytes() >= from + 2 * rex_audio.Flavor.microphone.format().bytesPerSecond();
        }
    };
    Pinged.from = leg.sentBytes();
    leg.engine.stream(leg.host.handle, .microphone).?.retry();
    try leg.pumpUntil(10_000, Pinged.reached);
    std.debug.print("audio leg: microphone pinged rex at {d} bytes sent and went on to {d}\n", .{ Pinged.from, leg.sentBytes() });
    const sent = leg.sentBytes();
    const dropped = blk: {
        const s = leg.engine.stream(leg.host.handle, .microphone).?;
        defer s.queue.unlock();
        break :blk s.queue.lock().dropped;
    };
    _ = leg.engine.lines.turn(leg.host.handle, .microphone, false);
    try leg.pumpUntil(5_000, Leg.quiet);
    stopHostSide(recorder);
    recording = false;
    const recorded = try std.Io.Dir.cwd().readFileAlloc(os.io(), mic_path, a, .limited(1 << 24));
    defer a.free(recorded);
    var tone: usize = 0;
    for (std.mem.bytesAsSlice(i16, recorded[0 .. recorded.len / 2 * 2])) |sample| {
        if (sample != 0) tone += 1;
    }
    std.debug.print("audio leg: microphone sent {d} bytes as {d} messages of {d}, dropped {d}; the host recorded {d} bytes, {d} samples of them tone\n", .{ sent, sent / rex_audio.message_bytes, rex_audio.message_bytes, dropped, recorded.len, tone });
    try testing.expectEqual(@as(usize, 0), dropped);
    try testing.expect(tone > 0);

    try testing.expectEqual(desk_audio.Offer.offered, leg.engine.lines.turn(leg.host.handle, .speaker, true));
    try leg.pumpUntil(10_000, Leg.speakerOpen);
    const player = try hostSide("NOM_AUDIO_LEG_SPEAKER_HOST");
    var playing = true;
    defer if (playing) stopHostSide(player);
    try leg.pumpUntil(15_000, Leg.speakerHeard);
    const heard = leg.heardBytes();
    stopHostSide(player);
    playing = false;
    _ = leg.engine.lines.turn(leg.host.handle, .speaker, false);
    try leg.pumpUntil(5_000, Leg.quiet);
    const Played = struct {
        var path: []const u8 = "";
        var want: u64 = 0;
        fn reached(_: *Leg) bool {
            return sizeOf(path) >= want;
        }
    };
    Played.path = speaker_path;
    Played.want = heard;
    leg.pumpUntil(5_000, Played.reached) catch {};
    std.debug.print("audio leg: speaker received {d} bytes; the sink wrote {d}\n", .{ heard, sizeOf(speaker_path) });
    try testing.expectEqual(heard, sizeOf(speaker_path));
}
