//! The GUI tests' rig: a window on the launcher's throwaway rex, a
//! windowless client, and the waits and reads the window tests share.
const std = @import("std");
const os = @import("../os.zig");
const g = @import("gobject.zig");
const c = g.c;
const display_guard = @import("test_display_guard.zig");
const test_pointer = @import("test_pointer.zig");
const test_keyboard = @import("test_keyboard.zig");
const test_icons = @import("test_icons.zig");
const store_mod = @import("../desk/store.zig");
const api = @import("../rex/api.zig");
const endpoint = @import("../rex/endpoint.zig");
const config_mod = @import("../desk/config.zig");
const desk_toasts = @import("../desk/toasts.zig");
const update = @import("../desk/update.zig");
const install = @import("../install.zig");
const fixture = @import("../desk/fixture.zig");
const keymap = @import("../desk/keymap.zig");
const rows = @import("../desk/rows.zig");
const log = @import("../log.zig");
const watch = @import("../watch.zig");
const prefs = @import("../desk/prefs.zig");
const application = @import("application.zig");
const save_mod = @import("save.zig");
const rgbaOf = @import("settings_themes.zig").rgbaOf;
const Window = @import("window.zig").Window;
const Wakes = @import("wakes.zig").Wakes;
const TerminalWidget = @import("terminal_widget.zig").TerminalWidget;

const a = std.heap.c_allocator;

/// The hover card's clock in the rig's windows: it moves only when a test
/// moves it, so no card opens under a test that isn't about it.
pub var clock_ms: u64 = 1;

pub fn testClock() u64 {
    return clock_ms;
}

pub const Options = struct {
    /// Start the private compositor's virtual keyboard before the window
    /// exists, so the seat has a keyboard and the window can be active.
    keyboard: bool = false,
    /// The address of the rex the window dials; null is the launcher's,
    /// NOM_GUI_TEST_REX. NOM_GUI_TEST_REX2 is reached over TCP alone, so
    /// every block on it is remote.
    rex: ?[]const u8 = null,
    /// No prefs.json before the window opens, and none left once it closes.
    fresh_prefs: bool = false,
    /// The launcher's rexes keep what an earlier window left, for a window
    /// that must find its sessions; else `emptyRexes` runs first.
    keep_sessions: bool = false,
};

/// A window on the launcher's throwaway rex, pumped on the store's wakes as
/// the application pumps it. It lives on the heap and is never freed: a
/// pane's worker may still wake it while the test unwinds.
pub const Rig = struct {
    store: store_mod.Store = undefined,
    app: ?*c.AdwApplication = null,
    win: ?*Window = null,
    config_path: [:0]u8 = undefined,
    pump: application.StorePump = undefined,
    /// The window's prefs.json saver, as the application's: it outlives the
    /// window, and close waits for its last write.
    save: save_mod.Save = undefined,
    has_save: bool = false,
    keyboard_device: ?test_keyboard.Keyboard = null,
    has_config: bool = false,
    /// What `rewrite` wrote last, which `waitRead` waits for the window to hold.
    rewritten: []const u8 = "",
    closed: bool = false,
    fresh_prefs: bool = false,
    views_held: bool = false,
    relaunching: ?[:0]const u8 = null,

    /// Opens the window with `config` as its config.toml, which stays
    /// until close: the window follows it.
    pub fn open(config: []const u8) !*Rig {
        return openWith(config, .{});
    }

    pub fn openWith(config: []const u8, options: Options) !*Rig {
        try display_guard.requireOwnedDisplay();
        log.open();
        try watch.start();
        application.hookPoll();
        const rex_text = options.rex orelse try env("NOM_GUI_TEST_REX");
        if (options.fresh_prefs) removePrefs();
        if (!options.keep_sessions) try emptyRexes();
        const self = try a.create(Rig);
        self.* = .{ .pump = application.StorePump.init(self, pumpStore), .fresh_prefs = options.fresh_prefs };
        self.store = store_mod.Store.init(a, self.pump.waker());
        self.store.waits_ms = &test_waits_ms;
        errdefer self.close();
        c.adw_init();
        animations(false);
        self.app = c.adw_application_new("dev.nom.Test", c.G_APPLICATION_NON_UNIQUE).?;
        if (c.g_application_register(@ptrCast(self.app), null, null) == 0) return error.TestNoApplication;
        const parsed = try endpoint.parse(rex_text);
        _ = try self.store.addHost("rig", "", parsed.tries(), .{});
        const dir = try config_mod.configDir(a);
        defer a.free(dir);
        self.config_path = try std.fmt.allocPrintSentinel(a, "{s}/config.toml", .{dir}, 0);
        self.has_config = true;
        const dir_z = try a.dupeSentinel(u8, dir, 0);
        defer a.free(dir_z);
        _ = c.g_mkdir_with_parents(dir_z.ptr, 0o700);
        try self.rewrite(config);
        if (options.keyboard) self.keyboard_device = try test_keyboard.Keyboard.start();
        self.save.init(a, @ptrCast(self.app.?));
        self.has_save = true;
        self.win = try Window.create(a, self.app.?, &self.store, &self.save, deaf, no_devices);
        g.connect(self.app.?, "window-removed", &removed, self);
        self.win.?.clock = &testClock;
        self.win.?.refresh();
        // The first load after startup lists the person's themes.
        try self.waitRead(0);
        return self;
    }

    /// Another client on the rex at `rex_text`, as another computer's app:
    /// its own control connection, pumped on its own wakes, and no window.
    pub fn openClient(rex_text: []const u8) !*Rig {
        const self = try a.create(Rig);
        self.* = .{ .pump = application.StorePump.init(self, pumpStore) };
        self.store = store_mod.Store.init(a, self.pump.waker());
        self.store.waits_ms = &test_waits_ms;
        errdefer self.close();
        _ = try self.store.addHost("other", "", (try endpoint.parse(rex_text)).tries(), .{});
        try self.until(.{ .host_up = self.host() });
        return self;
    }

    /// Empties the launcher's two rexes, as it started them, before a window
    /// opens: no session on either, and no host two on the first's list. A
    /// client on each destroys every session it lists, each answer awaited,
    /// then waits until it lists none.
    fn emptyRexes() !void {
        for ([_][:0]const u8{ "NOM_GUI_TEST_REX", "NOM_GUI_TEST_REX2" }) |name| {
            const client = try openClient(try env(name));
            defer client.close();
            const h = client.host();
            try client.until(.{ .hosts_read = h });
            if (client.hostNamed("two")) |two| try client.call("hosts.remove", .{ .id = two.listed_id });
            // Each answer pumps the store, which changes the list.
            const ids = try a.alloc(api.SessionId, h.sessions.items.len);
            defer a.free(ids);
            for (h.sessions.items, ids) |s, *id| id.* = s.id;
            for (ids) |id| try client.call("session.destroy", .{ .session_id = id });
            try test_pointer.spinUntil(h, noSessions);
        }
    }

    pub fn noSessions(h: *store_mod.Host) bool {
        return h.sessions.items.len == 0;
    }

    pub fn close(self: *Rig) void {
        if (self.closed) return;
        self.closed = true;
        if (self.keyboard_device) |held| {
            held.stop();
            self.keyboard_device = null;
        }
        self.closeWindow();
        // The window's last writes land before prefs.json and config.toml go.
        if (self.has_save) {
            self.until(.saved) catch @panic("the last write never landed");
            self.save.deinit();
        }
        if (self.fresh_prefs) removePrefs();
        if (self.has_config) _ = c.g_remove(self.config_path.ptr);
        if (self.rewritten.len > 0) a.free(self.rewritten);
        if (self.store.open_owners != 0) @panic("a reply's owner is still open");
        self.store.deinit();
        _ = c.g_idle_remove_by_data(&self.pump);
        if (self.app) |app| {
            g.unref(app);
            log.global.close();
        }
        self.app = null;
    }

    /// The window goes as the person closes it, and the rig's config.toml
    /// stays until close: what the window put is still written.
    pub fn closeWindow(self: *Rig) void {
        if (self.win) |win| {
            var unrealized: Unrealized = .{ .win = win };
            g.connect(win.window, "unrealize", &Unrealized.count, &unrealized);
            const fatal = c.g_log_set_always_fatal(c.G_LOG_LEVEL_CRITICAL);
            defer _ = c.g_log_set_always_fatal(fatal);
            c.gtk_window_close(@ptrCast(win.window));
            if (win.monitors.items.len != 0 or win.reload_source != 0) @panic("a destroyed window still watches config.toml");
            if (c.g_main_context_find_source_by_user_data(null, win) != null) @panic("a destroyed window left a source holding it");
            if ((unrealized.panes orelse 1) != 0) @panic("a pane outlived the window's widget tree");
        }
    }

    fn removed(app: *c.GtkApplication, window: *c.GtkWindow, data: ?*anyopaque) callconv(.c) void {
        const self: *Rig = @ptrCast(@alignCast(data));
        const win = self.win orelse return;
        if (@as(*c.GtkWindow, @ptrCast(win.window)) != window) return;
        self.relaunching = win.relaunching;
        windowRemoved(app, window, win);
        self.win = null;
    }

    pub fn windowGone(self: *Rig) bool {
        return self.win == null;
    }

    fn pumpStore(ctx: ?*anyopaque) void {
        const self: *Rig = @ptrCast(@alignCast(ctx));
        if (self.views_held) return;
        if (self.win) |w| w.pump() else self.store.pump();
    }

    pub fn landViews(self: *Rig) void {
        self.views_held = false;
        pumpStore(self);
    }

    pub fn landInOneRefresh(self: *Rig, awaited: anytype, comptime reached: fn (@TypeOf(awaited)) bool) !void {
        const Held = struct {
            store: *store_mod.Store,
            awaited: @TypeOf(awaited),
            fn landed(held: @This()) bool {
                held.store.pump();
                return reached(held.awaited);
            }
        };
        const win = self.win.?;
        win.refresh();
        try test_pointer.spinUntil(Held{ .store = &self.store, .awaited = awaited }, Held.landed);
        try wipeDrawnWords(win);
        win.refresh();
        self.landViews();
    }

    const unanswered = std.math.maxInt(u64);

    pub fn leaveSplitUnanswered(self: *Rig, h: *store_mod.Host) !void {
        try h.pending.put(self.store.alloc, unanswered, .{ .purpose = .none, .sent_ns = self.store.now(), .method = .of("session.new_split"), .counted = false });
    }

    pub fn answerSplit(self: *Rig, h: *store_mod.Host) void {
        _ = h.pending.remove(unanswered);
        self.win.?.refresh();
    }

    fn wipeDrawnWords(win: *Window) !void {
        _ = win.arena.reset(.retain_capacity);
        const capacity = win.arena.queryCapacity();
        while (win.arena.queryCapacity() == capacity) (try win.arena.allocator().create(u8)).* = 0xff;
    }

    pub fn keyboard(self: *Rig) *test_keyboard.Keyboard {
        return &self.keyboard_device.?;
    }

    /// Starts the virtual keyboard on first use; `close` stops it. For a test that needs the window inactive until a key exists.
    pub fn startKeyboard(self: *Rig) !*test_keyboard.Keyboard {
        if (self.keyboard_device == null) self.keyboard_device = try test_keyboard.Keyboard.start();
        return &self.keyboard_device.?;
    }

    /// Replaces config.toml at once, as an editor's atomic save does.
    pub fn rewrite(self: *Rig, text: []const u8) !void {
        if (c.g_file_set_contents(self.config_path.ptr, text.ptr, @intCast(text.len), null) == 0) return error.TestConfigNotWritten;
        try self.wrote(text);
    }

    pub fn apply(self: *Rig, text: []const u8) !void {
        const reads = self.win.?.config_reads;
        try self.rewrite(text);
        try self.waitRead(reads);
    }

    /// Writes config.toml in place, truncated first, as an editor that
    /// doesn't replace the file does.
    pub fn writeInPlace(self: *Rig, text: []const u8) !void {
        try writeFile(self.config_path, text);
        try self.wrote(text);
    }

    fn wrote(self: *Rig, text: []const u8) !void {
        if (self.rewritten.len > 0) a.free(self.rewritten);
        self.rewritten = "";
        self.rewritten = try a.dupe(u8, text);
    }

    /// Waits until the window has read config.toml once more than `reads`
    /// and holds what `rewrite` wrote last, with no load in flight, owed or
    /// waiting for quiet: a load that read before the rewrite isn't it.
    pub fn waitRead(self: *Rig, reads: u32) !void {
        const Read = struct {
            win: *Window,
            reads: u32,
            text: []const u8,
            fn reached(s: @This()) bool {
                return settled(s.win, s.reads) and std.mem.eql(u8, s.win.cfg.source, s.text);
            }
        };
        try test_pointer.spinUntil(Read{ .win = self.win.?, .reads = reads, .text = self.rewritten }, Read.reached);
    }

    pub fn settled(win: *Window, reads: u32) bool {
        return win.config_reads > reads and !win.reload.loading and !win.reload.owed and win.reload_source == 0;
    }

    /// Whether a write to path is in flight or waiting: where a write that
    /// shouldn't happen would be, before it lands.
    pub fn writing(self: *Rig, path: []const u8) bool {
        return self.save.saver.holds(path);
    }

    pub fn host(self: *Rig) *store_mod.Host {
        return self.store.hosts.items[0];
    }

    /// Calls `method` on a windowless client and waits for rex's answer,
    /// which must be no error.
    pub fn call(self: *Rig, method: []const u8, value: anytype) !void {
        _ = try self.answerHas(method, value, "");
    }

    /// A rig with a window can't wait on an answer: the window takes
    /// every outcome its host holds.
    pub fn answerHas(self: *Rig, method: []const u8, value: anytype, needle: []const u8) !bool {
        if (self.win != null) return error.TestRigHasWindow;
        const owner = self.store.open();
        defer self.store.close(owner);
        if (self.host().callWith(method, value, .{ .reply = .{ .owner = owner } }) == null) return error.TestNotSent;
        const Answered = struct {
            rig: *Rig,
            owner: store_mod.Owner,
            needle: []const u8,
            ok: ?bool = null,
            has: bool = false,
            fn reached(s: *@This()) bool {
                for (s.rig.host().outcomes.items) |o| if (o.owner == s.owner) {
                    s.ok = o.ok();
                    s.has = std.mem.indexOf(u8, o.text(), s.needle) != null;
                    if (!o.ok()) std.debug.print("{s}\n", .{o.text()});
                    return true;
                };
                return false;
            }
        };
        var answered: Answered = .{ .rig = self, .owner = owner, .needle = needle };
        try test_pointer.spinUntil(&answered, Answered.reached);
        if (!answered.ok.?) return error.TestCallFailed;
        return answered.has;
    }

    pub fn hostNamed(self: *Rig, name: []const u8) ?*store_mod.Host {
        for (self.store.hosts.items) |h| if (std.mem.eql(u8, h.name, name)) return h;
        return null;
    }

    /// The calls of `method` the rig's host made since `from`, by the
    /// store's clock.
    pub fn sent(self: *Rig, method: []const u8, from: u64) usize {
        return records(self.host(), .call, method, from);
    }

    /// The launcher's second rex as the host "two", put on the first's host
    /// list if it isn't already, waited for until it is up.
    pub fn second(self: *Rig) !*store_mod.Host {
        // rex hears hosts.put only on an up link, and "two" may look
        // missing until the own host's list has been read.
        try self.until(.{ .hosts_read = self.host() });
        if (self.hostNamed("two") == null) {
            const two = std.mem.span(os.getenv("NOM_GUI_TEST_REX2") orelse return error.TestNoRex2);
            _ = self.host().callWith("hosts.put", .{ .host = .{ .label = "two", .endpoints = .{two} } }, .none);
        }
        const Up = struct {
            fn reached(rig: *Rig) bool {
                return upAndSynced(rig.hostNamed("two") orelse return false);
            }
        };
        try test_pointer.spinUntil(self, Up.reached);
        return self.hostNamed("two").?;
    }

    /// Host `h` leaves rex's list and is put back: rex drops it, the window is
    /// pumped until the store has freed it, then the launcher's second rex is
    /// listed again and waited for until it is up and synced. Returns the new
    /// host, which may sit at the freed one's address.
    pub fn dropAndPutBack(self: *Rig, h: *store_mod.Host) !*store_mod.Host {
        const win = self.win.?;
        const listed = try a.dupe(u8, h.listed_id);
        defer a.free(listed);
        _ = self.host().callWith("hosts.remove", .{ .id = listed }, .none);
        const by = os.monotonicNs() + 5 * std.time.ns_per_s;
        while (self.hostNamed("two") != null) : (win.pump()) if (os.monotonicNs() > by) return error.TestHung;
        win.pump();
        return self.second();
    }

    pub fn newSession(self: *Rig) !*TerminalWidget {
        try self.until(.{ .host_up = self.host() });
        const before = self.win.?.place.session;
        self.win.?.run(.{ .action = .session_new });
        const Shown = struct {
            rig: *Rig,
            before: @TypeOf(before),
            term: ?*TerminalWidget = null,

            fn reached(s: *@This()) bool {
                const now = s.rig.win.?.place.session orelse return false;
                if (s.before) |held| if (held.eql(now)) return false;
                s.term = s.rig.findPane(now, null, true);
                return s.term != null and Gridded.reached(.{ .term = s.term.? });
            }
        };
        var shown: Shown = .{ .rig = self, .before = before };
        try test_pointer.spinUntil(&shown, Shown.reached);
        return shown.term.?;
    }

    /// A session of one shell that rex makes on `h`, as another client
    /// asks, once the store lists it by `label`: its id.
    pub fn sessionOn(self: *Rig, h: *store_mod.Host, label: []const u8) !api.SessionId {
        _ = h.callWith("session.create", .{ .label = label, .initial_windows = .{.{ .layout = .{ .block = .{ .flavor = api.shell_flavor } } }} }, .none);
        try self.until(.{ .session_named = .{ .host = h, .name = label } });
        for (h.sessions.items) |s| if (std.mem.eql(u8, s.label, label)) return s.id;
        unreachable;
    }

    /// A new tab through New Tab, once its pane has drawn: a pane in `first`'s
    /// session that is none of `others`.
    pub fn newTab(self: *Rig, first: Block, others: []const Block) !Block {
        self.win.?.run(.{ .action = .tab_new });
        return self.tabAppears(first, others);
    }

    pub fn tabAppears(self: *Rig, first: Block, others: []const Block) !Block {
        const NewTab = struct {
            rig: *Rig,
            first: Block,
            others: []const Block,
            term: ?*TerminalWidget = null,
            fn reached(s: *@This()) bool {
                for (s.rig.win.?.tabs.terms()) |f| if (f.term) |t| if (t.pane.session.eql(s.first.session) and !t.pane.block.eql(s.first.block) and !s.known(t) and t.drawn > 0 and t.last_fit != null) {
                    s.term = t;
                    return true;
                };
                return false;
            }
            fn known(s: *const @This(), t: *TerminalWidget) bool {
                for (s.others) |o| if (t.pane.block.eql(o.block)) return true;
                return false;
            }
        };
        var new_tab: NewTab = .{ .rig = self, .first = first, .others = others };
        try test_pointer.spinUntil(&new_tab, NewTab.reached);
        return Block.of(self, new_tab.term.?);
    }

    pub fn splitBeside(self: *Rig, rig: *Rig, of: Block) !Block {
        try self.call("session.new_split", .{ .session_id = of.session, .anchor_id = of.block, .direction = "horizontal", .side = "after", .layout = .{ .block = .{ .flavor = api.shell_flavor } }, .focus = true });
        const Split = struct {
            rig: *Rig,
            of: Block,
            fn made(s: @This()) ?*TerminalWidget {
                const focused = s.rig.win.?.tabs.focused orelse return null;
                if (focused.eql(s.of.block)) return null;
                return s.rig.findPane(s.of.session, focused, false);
            }
            fn reached(s: @This()) bool {
                return s.made() != null;
            }
        };
        const split: Split = .{ .rig = rig, .of = of };
        try test_pointer.spinUntil(split, Split.reached);
        return Block.of(rig, split.made().?);
    }

    pub fn raisePrompt(self: *Rig) !void {
        const alloc = self.store.alloc;
        try self.host().raised.append(alloc, .{
            .type = try alloc.dupe(u8, "client_prompt_requested"),
            .payload = try alloc.dupe(u8, "{\"call_id\":\"cover\",\"timeout_ms\":60000,\"prompt\":{\"kind\":\"input\",\"title\":\"attic\",\"placeholder\":\"Password\"}}"),
        });
        self.win.?.pump();
    }

    pub fn closeBeside(self: *Rig, rig: *Rig, closing: Block, next: api.BlockId) !void {
        try self.call("block.close", .{ .session_id = closing.session, .block_id = closing.block });
        try test_pointer.spinUntil(Focus{ .win = rig.win.?, .block = next }, Focus.reached);
    }

    pub fn write(self: *Rig, term: *TerminalWidget, text: []const u8) void {
        _ = self.host().blockCall("com.superlogical.terminal.write", term.pane.session, term.pane.block, .{ .data = text }, .none);
    }

    /// Starts the probe in the pane's shell with `mode`, and waits for it
    /// to say it is ready: it reads raw, so every byte rex gives it shows.
    pub fn probe(self: *Rig, term: *TerminalWidget, mode: []const u8) !void {
        var path_buf: [512]u8 = undefined;
        const dir = std.mem.span(os.getenv("XDG_RUNTIME_DIR") orelse return error.TestNoRuntimeDir);
        const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/nom-probe.py", .{dir}, 0);
        var err: ?*c.GError = null;
        if (c.g_file_set_contents(path.ptr, probe_source.ptr, probe_source.len, &err) == 0) {
            if (err) |held| c.g_error_free(held);
            return error.TestProbeNotWritten;
        }
        var line_buf: [600]u8 = undefined;
        self.write(term, try std.fmt.bufPrint(&line_buf, "python3 -I -B {s} {s}\r", .{ path, mode }));
        var ready_buf: [64]u8 = undefined;
        try waitScreen(term, try std.fmt.bufPrint(&ready_buf, "probe {s} ready", .{mode}));
    }

    /// Waits for one of the recurring facts, and says what it saw when the
    /// fact never comes.
    pub fn until(self: *Rig, fact: Fact) !void {
        const wait: Wait = .{ .rig = self, .fact = fact };
        test_pointer.spinUntil(wait, Wait.reached) catch |err| {
            if (err == error.TestHung) {
                std.debug.print("test rig: timed out waiting for {s}; ", .{@tagName(fact)});
                describe(self, fact);
                std.debug.print("\n", .{});
            }
            return err;
        };
    }

    pub fn showDrawn(self: *Rig, h: *store_mod.Host, s: api.SessionId) !void {
        self.win.?.showSession(h, s);
        try self.until(.{ .pane_drawn = .{ .rig = self, .session = s, .fit = false } });
    }

    /// The window's pane of `session` and `block`, when it has drawn a frame,
    /// and, with `fit`, GTK has laid it out.
    pub fn findPane(self: *Rig, session: ?api.SessionId, block: ?api.BlockId, fit: bool) ?*TerminalWidget {
        const win = self.win orelse return null;
        for (win.tabs.terms()) |frame| {
            const term = frame.term orelse continue;
            if (session) |wanted| if (!term.pane.session.eql(wanted)) continue;
            if (block) |wanted| if (!term.pane.block.eql(wanted)) continue;
            if (term.drawn > 0 and (!fit or term.last_fit != null)) return term;
        }
        return null;
    }

    pub fn expectToast(self: *Rig, key: desk_toasts.Key, title: []const u8, body: []const u8) !desk_toasts.Toast {
        try self.until(.{ .toast = .{ .win = self.win.?, .key = key } });
        const toast = toastOf(self.win.?, key).?;
        try std.testing.expectEqualStrings(title, toast.title);
        try std.testing.expectEqualStrings(body, toast.body);
        return toast;
    }

    pub fn removePrefs() void {
        const path = prefs.path(a) catch return;
        defer a.free(path);
        _ = c.g_remove(path.ptr);
    }
};

/// A block by its ids, which outlive its pane's widget.
pub const Block = struct {
    session: api.SessionId,
    block: api.BlockId,
    tab: api.WindowId,

    pub fn of(rig: *Rig, term: *TerminalWidget) !Block {
        const v = rig.host().view(term.pane.session) orelse return error.TestNoView;
        const w = v.windowOf(term.pane.block) orelse return error.TestNoTab;
        return .{ .session = term.pane.session, .block = term.pane.block, .tab = w.window_id orelse return error.TestNoTab };
    }

    /// Reports a program status from the block's shell, as a program writes
    /// OSC 7501.
    pub fn report(self: Block, rig: *Rig, state: []const u8) void {
        var buf: [96]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "printf '\\033]7501;state={s}\\007'\r", .{state}) catch unreachable;
        _ = rig.host().blockCall("com.superlogical.terminal.write", self.session, self.block, .{ .data = line }, .none);
    }

    pub fn shown(self: Block, rig: *Rig) !*TerminalWidget {
        const Drawn = struct {
            rig: *Rig,
            block: api.BlockId,
            term: ?*TerminalWidget = null,
            fn reached(s: *@This()) bool {
                s.term = s.rig.findPane(null, s.block, true);
                const t = s.term orelse return false;
                return c.gtk_widget_get_mapped(t.area) != 0;
            }
        };
        var drawn: Drawn = .{ .rig = rig, .block = self.block };
        try test_pointer.spinUntil(&drawn, Drawn.reached);
        return drawn.term.?;
    }
};

pub fn env(name: [:0]const u8) ![:0]const u8 {
    return std.mem.span(os.getenv(name) orelse return error.TestNoEnv);
}

/// GtkApplication's window-removed, as App's in application.zig: the
/// window goes through Window.removed. A test that makes its own window
/// connects it too.
pub fn windowRemoved(_: *c.GtkApplication, window: *c.GtkWindow, data: ?*anyopaque) callconv(.c) void {
    const win: *Window = @ptrCast(@alignCast(data));
    if (@as(*c.GtkWindow, @ptrCast(win.window)) == window) win.removed();
}

const Unrealized = struct {
    win: *Window,
    panes: ?usize = null,

    fn count(_: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        const self: *Unrealized = @ptrCast(@alignCast(data));
        self.panes = self.win.tabs.frames.count();
    }
};

pub const Popover = enum { ask, card, menu, keys };

pub const ToastFact = struct { win: *Window, key: desk_toasts.Key, present: bool = true };
pub const Attempted = struct { host: *store_mod.Host, from: u64 };
pub const Sessions = struct { host: *store_mod.Host, at_least: usize };
pub const SessionNamed = struct { host: *store_mod.Host, name: []const u8, present: bool = true };
pub const PopoverFact = struct { win: *Window, kind: Popover, open: bool = true };
pub const PaletteFact = struct { win: *Window, open: bool, record: ?bool = null };
pub const TypedFact = struct { win: *Window, text: []const u8 };
pub const PaneDrawn = struct {
    rig: *Rig,
    session: ?api.SessionId = null,
    block: ?api.BlockId = null,
    /// Also wait for GTK's layout of the pane, not only its first frame.
    fit: bool = true,
};
pub const KeymapFetched = struct { host: *store_mod.Host, from: u64 };
pub const Drew = struct { term: *TerminalWidget, from: u64 };
pub const DrawnHas = struct { term: *TerminalWidget, needle: []const u8 };
/// A test's own answer to a call that answers on the main loop.
pub const Answer = struct { what: []const u8, done: bool = false };
/// A path's deletions as inotify reports them: a file made and then
/// deleted, which its absence alone can't tell from one never made.
pub const Deletions = struct {
    path: [:0]const u8,
    monitor: ?*c.GFileMonitor = null,
    n: usize = 0,

    pub fn watch(self: *Deletions) void {
        const file = c.g_file_new_for_path(self.path.ptr).?;
        defer g.unref(file);
        self.monitor = c.g_file_monitor_file(file, c.G_FILE_MONITOR_NONE, null, null).?;
        g.connect(self.monitor.?, "changed", &changed, self);
    }

    pub fn stop(self: *Deletions) void {
        _ = c.g_file_monitor_cancel(self.monitor.?);
        g.unref(self.monitor.?);
    }

    fn changed(_: *c.GFileMonitor, _: *c.GFile, _: ?*c.GFile, event: c.GFileMonitorEvent, data: ?*anyopaque) callconv(.c) void {
        const self: *Deletions = @ptrCast(@alignCast(data));
        if (event == c.G_FILE_MONITOR_EVENT_DELETED) self.n += 1;
    }
};

pub const Activations = struct {
    count: u32 = 0,

    pub fn watch(self: *Activations, list: *c.GtkWidget) void {
        g.connect(list, "row-activated", &activated, self);
    }

    pub fn reached(self: *const Activations) bool {
        return self.count >= 1;
    }

    fn activated(_: *c.GtkListBox, _: *c.GtkListBoxRow, data: ?*anyopaque) callconv(.c) void {
        const self: *Activations = @ptrCast(@alignCast(data.?));
        self.count += 1;
    }
};

pub const no_devices: @import("audio.zig").Devices = .{ .source = null, .sink = null };

pub const test_waits_ms = [_]i64{ 50, 100, 200, 400, 800, 1500 };

pub fn deaf(_: *Wakes) void {}

pub const Fact = union(enum) {
    active: *Window,
    inactive: *Window,
    unfocused: *Window,
    toast: ToastFact,
    host_up: *store_mod.Host,
    host_down: *store_mod.Host,
    host_failed: *store_mod.Host,
    /// The host is up and synced, and has read its host list.
    hosts_read: *store_mod.Host,
    host_named: []const u8,
    attempted: Attempted,
    up_again: Attempted,
    sessions: Sessions,
    session_named: SessionNamed,
    popover: PopoverFact,
    palette: PaletteFact,
    typed: TypedFact,
    pane_drawn: PaneDrawn,
    keymap_fetched: KeymapFetched,
    drew: Drew,
    drawn_has: DrawnHas,
    /// The window's one own forward listens on its port.
    listening: *Window,
    answer: *const Answer,
    deleted: *const Deletions,
    reloaded: *Window,
    /// The rig's window has read config.toml since that many reads, and no
    /// load has started, is owed or waits for quiet.
    config_read: u32,
    /// Every file nom writes holds its last change: nothing changed since
    /// prefs.json's last offer, and no write in flight or waiting.
    saved,
};

const Wait = struct {
    rig: *Rig,
    fact: Fact,

    fn reached(self: Wait) bool {
        return switch (self.fact) {
            .active => |win| c.gtk_window_is_active(@ptrCast(win.window)) != 0,
            .inactive => |win| c.gtk_window_is_active(@ptrCast(win.window)) == 0,
            .unfocused => |win| c.gtk_window_is_active(@ptrCast(win.window)) == 0 and c.gdk_toplevel_get_state(@ptrCast(c.gtk_native_get_surface(@ptrCast(win.window)).?)) & c.GDK_TOPLEVEL_STATE_FOCUSED == 0,
            .toast => |f| (toastOf(f.win, f.key) != null) == f.present,
            .host_up => |h| upAndSynced(h),
            .host_down => |h| h.conn == .down,
            .host_failed => |h| h.conn == .down and h.conn.down.failed,
            .hosts_read => |h| upAndSynced(h) and h.hosts_gen > 0,
            .host_named => |name| self.rig.hostNamed(name) != null,
            .attempted => |f| downs(f.host) > f.from,
            .up_again => |f| upAndSynced(f.host) and f.host.link.up_gen.? > f.from,
            .sessions => |f| f.host.sessions.items.len >= f.at_least,
            .session_named => |f| named: {
                const present = for (f.host.sessions.items) |s| {
                    if (std.mem.eql(u8, s.label, f.name)) break true;
                } else false;
                break :named present == f.present;
            },
            .popover => |f| popoverOpen(f.win, f.kind) == f.open,
            .palette => |f| f.win.palette.open == f.open and (f.record == null or f.win.palette.opts.record == f.record.?),
            .typed => |f| std.mem.eql(u8, g.editableText(f.win.palette.entry), f.text),
            .pane_drawn => |f| f.rig.findPane(f.session, f.block, f.fit) != null,
            .keymap_fetched => |f| f.host.keymap_gen != f.from,
            .drew => |f| f.term.stats.draws > f.from,
            .drawn_has => |f| drawnHas(f.term, f.needle),
            .listening => |win| win.fwd.children.items.len == 1 and win.fwd.children.items[0].port != null,
            .answer => |f| f.done,
            .deleted => |f| f.n > 0,
            .reloaded => |win| win.waiting(.reload) == 0 and win.reload_answer == null,
            .config_read => |reads| Rig.settled(self.rig.win.?, reads),
            .saved => allSaved(&self.rig.save),
        };
    }
};

/// Every file nom writes holds what the window keeps, or its last change
/// once it has gone: nothing due and nothing in flight or waiting.
pub fn allSaved(save: *const save_mod.Save) bool {
    const kept = save.kept orelse return save.saver.flight == null;
    return !save.saver.due(kept) and save.saver.flight == null;
}

pub fn shownTabRow(win: *Window) ?*c.GtkWidget {
    const view = (win.shownHost() orelse return null).view(win.place.session orelse return null) orelse return null;
    const tab = win.place.tab(view) orelse return null;
    const row = (cellOf(win, .{ .kind = .tab, .id = tab.uuid }) orelse return null).row;
    return if (c.gtk_widget_has_css_class(row, "nom-row-shown") != 0) row else null;
}

pub const Cell = struct { row: *c.GtkWidget, motion: *c.GtkEventController, stack: *c.GtkWidget };

pub fn cellOf(win: *Window, key: rows.Key) ?Cell {
    if (win.cfg.config.sidebar.layout == .above) {
        const tab = win.bar.cells.get(key) orelse return null;
        return .{ .row = tab.row, .motion = tab.motion, .stack = tab.end.stack };
    }
    const cells = win.sidebar.cells.get(key) orelse return null;
    return .{ .row = cells.row, .motion = cells.motion, .stack = cells.end.stack };
}

pub fn placedAt(win: *Window, popover: *c.GtkWidget) !c.graphene_rect_t {
    const box = c.gtk_widget_get_first_child(popover).?;
    const drawn = try boundsIn(box, box);
    const at = try test_pointer.pointInWindow(win.window, box, drawn.origin.x, drawn.origin.y);
    return .{ .origin = .{ .x = @floatCast(at[0]), .y = @floatCast(at[1]) }, .size = drawn.size };
}

pub fn inScrollView(row: *c.GtkWidget) bool {
    const scroller = c.gtk_widget_get_ancestor(row, c.gtk_scrolled_window_get_type()) orelse return false;
    const b = boundsIn(row, scroller) catch return false;
    if (b.origin.x < 0 or b.origin.x + b.size.width > @as(f32, @floatFromInt(c.gtk_widget_get_width(scroller)))) return false;
    return b.origin.y >= 0 and b.origin.y + b.size.height <= @as(f32, @floatFromInt(c.gtk_widget_get_height(scroller)));
}

pub fn shownTabInView(win: *Window) bool {
    const row = shownTabRow(win) orelse return false;
    return if (win.cfg.config.sidebar.layout == .above) inScrollView(row) else win.sidebar.inView(row);
}

/// GTK has mapped the widget and given it a size: the compositor has
/// placed its window and GTK has allocated it.
pub fn laid(widget: *c.GtkWidget) bool {
    return c.gtk_widget_get_mapped(widget) != 0 and c.gtk_widget_get_width(widget) > 0 and c.gtk_widget_get_height(widget) > 0;
}

pub fn boundsIn(widget: *c.GtkWidget, of: *c.GtkWidget) !c.graphene_rect_t {
    var bounds: c.graphene_rect_t = undefined;
    if (c.gtk_widget_compute_bounds(widget, of, &bounds) == 0) return error.TestNoBounds;
    return bounds;
}

pub fn expectUntinted(win: *Window, grip: *c.GtkWidget) !void {
    try framesPainted(win.window);
    const at = try boundsIn(grip, win.window);
    const frame = try Pixels.read(win.window);
    defer frame.deinit();
    try std.testing.expectEqual(win.chrome().chromePalette().sidebar, frame.at(@intFromFloat(at.origin.x + at.size.width / 2), @intFromFloat(at.origin.y + 20)));
}

pub const AnswerIn = struct {
    h: *store_mod.Host,
    method: []const u8,

    pub fn reached(s: AnswerIn) bool {
        var buf: [32]u8 = undefined;
        const queues = s.h.link.line.shared.lock();
        defer s.h.link.line.shared.unlock();
        for (queues.inbox.items) |in| if (in == .message) {
            var calls = s.h.pending.iterator();
            while (calls.next()) |call| if (std.mem.eql(u8, call.value_ptr.method.text(), s.method)) {
                const id = std.fmt.bufPrint(&buf, "\"id\":\"{d}\"", .{call.key_ptr.*}) catch unreachable;
                if (std.mem.indexOf(u8, in.message.text, id) != null) return true;
            };
        };
        return false;
    }
};

/// How many records of `kind` named `name` the host's ring holds from
/// `from` on, by the store's clock.
pub fn records(h: *store_mod.Host, kind: store_mod.Record.Kind, name: []const u8, from: u64) usize {
    const runs = h.ring.held();
    if (h.ring.added > h.ring.items.len and runs[0][0].at_ns >= from) std.debug.panic("test rig: the ring dropped records a count of {s} from {d} needs", .{ name, from });
    var n: usize = 0;
    for (runs) |run| for (run) |r| {
        n += @intFromBool(r.kind == kind and r.at_ns >= from and std.mem.eql(u8, r.name.text(), name));
    };
    return n;
}

/// The window holds rex's answer to its offer: until then it keys on its
/// own defaults.
pub const KeymapAnswered = struct {
    rig: *Rig,

    pub fn reached(self: KeymapAnswered) bool {
        return self.rig.win.?.keymap_from == self.rig.host().handle;
    }
};

/// init.lua's path, as the host's keymap names it, once a keymap is fetched
/// after rex's answer to the window's offer.
pub fn initLuaOf(rig: *Rig, alloc: std.mem.Allocator) ![]const u8 {
    try test_pointer.spinUntil(KeymapAnswered{ .rig = rig }, KeymapAnswered.reached);
    const host = rig.host();
    const gen = host.keymap_gen;
    rig.win.?.store.fetchKeymap(host);
    try rig.until(.{ .keymap_fetched = .{ .host = host, .from = gen } });
    return (keymap.problemsOf(alloc, host.keymap_text).config orelse return error.TestNoConfigFile).path;
}

pub fn upAndSynced(h: *store_mod.Host) bool {
    return h.isUp() and h.synced;
}

pub fn downs(h: *store_mod.Host) u64 {
    return h.link.line.stats.downs.load(.monotonic);
}

fn popoverOpen(win: *Window, kind: Popover) bool {
    if (kind == .keys) return win.popovers.takesKeys();
    const widget = popoverWidget(win, kind);
    if (c.gtk_widget_get_mapped(widget) == 0) return false;
    if (kind == .menu) return c.gtk_widget_get_width(widget) > 0;
    const child = c.gtk_popover_get_child(@ptrCast(widget)) orelse return false;
    return c.gtk_widget_get_width(child) > 0;
}

/// The popover of `kind`; Keys, which is any that takes them, describes the menu.
fn popoverWidget(win: *Window, kind: Popover) *c.GtkWidget {
    return switch (kind) {
        .ask => @ptrCast(win.popovers.ask),
        .card => @ptrCast(win.popovers.card),
        .menu, .keys => win.popovers.menu,
    };
}

fn describe(rig: *Rig, fact: Fact) void {
    switch (fact) {
        .active, .inactive, .unfocused => |win| std.debug.print("window active={}", .{c.gtk_window_is_active(@ptrCast(win.window)) != 0}),
        .toast => |f| std.debug.print("toast present={}", .{toastOf(f.win, f.key) != null}),
        .host_up, .host_down, .host_failed => |h| std.debug.print("host {s} conn={t} synced={}", .{ h.name, h.conn, h.synced }),
        .hosts_read => |h| std.debug.print("host {s} conn={t} synced={} hosts_gen={d}", .{ h.name, h.conn, h.synced, h.hosts_gen }),
        .host_named => |name| std.debug.print("hosts={d}, wanted one named {s}", .{ rig.store.hosts.items.len, name }),
        .attempted, .up_again => |f| std.debug.print("host {s} conn={t} downs={d} up_gen={?d}, wanted more than {d}", .{ f.host.name, f.host.conn, downs(f.host), f.host.link.up_gen, f.from }),
        .sessions => |f| std.debug.print("host {s} sessions={d}, wanted at least {d}", .{ f.host.name, f.host.sessions.items.len, f.at_least }),
        .session_named => |f| std.debug.print("host {s} sessions={d}, wanted one named {s}", .{ f.host.name, f.host.sessions.items.len, f.name }),
        .popover => |f| std.debug.print("popover {s} mapped={} width={d}", .{ @tagName(f.kind), c.gtk_widget_get_mapped(popoverWidget(f.win, f.kind)) != 0, c.gtk_widget_get_width(popoverWidget(f.win, f.kind)) }),
        .palette => |f| std.debug.print("palette open={} record={}", .{ f.win.palette.open, f.win.palette.opts.record }),
        .typed => |f| std.debug.print("the box holds \"{s}\", wanted \"{s}\"", .{ g.editableText(f.win.palette.entry), f.text }),
        .pane_drawn => |f| std.debug.print("panes={d}, wanted a drawn pane", .{if (f.rig.win) |w| w.tabs.terms().len else 0}),
        .keymap_fetched => |f| std.debug.print("host {s} keymap_gen={d}, wanted a change from {d}", .{ f.host.name, f.host.keymap_gen, f.from }),
        .drew => |f| std.debug.print("pane draws={d}, wanted more than {d}", .{ f.term.stats.draws, f.from }),
        .drawn_has => |f| std.debug.print("pane drawn_gen={d}, wanted \"{s}\" drawn", .{ f.term.stats.drawn_gen, f.needle }),
        .listening => |win| std.debug.print("own forwards={d}", .{win.fwd.children.items.len}),
        .answer => |f| std.debug.print("{s} answered={}", .{ f.what, f.done }),
        .deleted => |f| std.debug.print("{s} deletions={d} exists={}", .{ f.path, f.n, c.g_file_test(f.path.ptr, c.G_FILE_TEST_EXISTS) != 0 }),
        .reloaded => |win| std.debug.print("reload waits={d} reload_answer={}", .{ win.waiting(.reload), win.reload_answer != null }),
        .config_read => |reads| std.debug.print("config reads={d}, wanted more than {d}", .{ rig.win.?.config_reads, reads }),
        .saved => std.debug.print("prefs offered={d} kept={d} in flight={} waiting={d}", .{ rig.save.saver.offered, if (rig.save.kept) |k| k.gen() else 0, rig.save.saver.flight != null, rig.save.saver.waiting.items.len }),
    }
}

/// Types into the palette's entry and presses Enter in it, as the person
/// answers what it asks.
pub fn enterText(win: *Window, text: [:0]const u8) void {
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), text.ptr);
    c.g_signal_emit_by_name(win.palette.entry, "activate");
}

/// Writes `path` in place, truncated first, as an editor that doesn't
/// replace the file does: config.toml, or the throwaway rex's init.lua at
/// the path its keymap names.
pub fn writeFile(path: []const u8, text: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(os.io(), path, .{ .truncate = true });
    defer file.close(os.io());
    try file.writeStreamingAll(os.io(), text);
}

pub const clock_plugin = "rex.plugin { name = \"clock\", module = \"clock\" }\n";
pub const broken_clock = "error(\"no such time zone\")\n";

pub fn clockModule(comptime time: []const u8) []const u8 {
    return "rex.block_type { name = \"example.clock.clock\", title = \"Clock\", draw = function(_, frame) frame:print(1, 1, \"" ++ time ++ "\") end }\n";
}

pub const PluginRuns = struct {
    host: *store_mod.Host,

    pub fn reached(s: PluginRuns) bool {
        const list = s.host.pluginList();
        return list.len == 1 and list[0].pid != null and list[0].availability == null;
    }
};

pub const NoticeGone = struct {
    win: *Window,
    block: api.BlockId,

    pub fn reached(s: NoticeGone) bool {
        const frame = s.win.tabs.frames.get(s.block) orelse return false;
        return !frame.pill.marked("nom-pill-notice");
    }
};

pub const PaneSays = struct {
    win: *Window,
    block: api.BlockId,
    words: []const u8,

    pub fn reached(s: PaneSays) bool {
        const frame = s.win.tabs.frames.get(s.block) orelse return false;
        return std.mem.eql(u8, frame.pill.nameText() orelse "", s.words);
    }
};

pub const clock_refused = "clock.lua: clock.lua:1: no such time zone";

pub const RexSized = struct {
    term: *TerminalWidget,

    pub fn reached(s: RexSized) bool {
        const shared = s.term.pane.shared.lock();
        defer s.term.pane.shared.unlock();
        const v = if (shared.viewport) |*held| held else return false;
        return v.cols == s.term.grid[0] and v.rows == s.term.grid[1];
    }
};

pub const Gridded = struct {
    term: *TerminalWidget,

    pub fn reached(s: Gridded) bool {
        return RexSized.reached(.{ .term = s.term }) and s.term.last_fit.?.scale == 1;
    }
};

/// The launcher's rex is the next test's: it loads a clean file again.
pub fn cleanLoad(rig: *Rig, init_lua: []const u8) !void {
    try writeFile(init_lua, "");
    rig.win.?.run(.{ .action = .config_reload });
    try rig.until(.{ .reloaded = rig.win.? });
}

/// Waits until the keymap's action `name` has `title`, or is gone when
/// `title` is the name, and Settings has drawn that keymap.
pub const Declared = struct {
    win: *Window,
    name: []const u8,
    title: []const u8,
    pub fn reached(d: @This()) bool {
        d.win.refresh();
        return std.mem.eql(u8, d.win.keymap.serverTitle(d.name), d.title);
    }
};

/// Records what the window would open, links and files, so no test
/// launches an app.
pub const Opened = struct {
    urls: std.ArrayList([]u8) = .empty,
    files: std.ArrayList([]u8) = .empty,

    /// Links, and names ssh's app, so no link asks for a real one; files
    /// go to the window's own launcher.
    pub fn installLinks(self: *Opened, win: *Window) void {
        win.opener = .{ .ctx = self, .open = open, .app = app };
    }

    /// Links and files; a scheme's app is the window's own lookup.
    pub fn installFiles(self: *Opened, win: *Window) void {
        win.opener = .{ .ctx = self, .open = open, .file = file };
    }

    fn open(ctx: ?*anyopaque, _: *Window, uri: [:0]const u8) void {
        const self: *Opened = @ptrCast(@alignCast(ctx));
        self.urls.append(a, a.dupe(u8, uri) catch @panic("out of memory")) catch @panic("out of memory");
    }

    fn file(ctx: ?*anyopaque, _: *Window, path: [:0]const u8) void {
        const self: *Opened = @ptrCast(@alignCast(ctx));
        self.files.append(a, a.dupe(u8, path) catch @panic("out of memory")) catch @panic("out of memory");
    }

    fn app(_: ?*anyopaque, win: *Window, scheme: [:0]const u8, serial: u64) void {
        win.linkApp(serial, if (std.mem.eql(u8, scheme, "ssh")) .{ .name = "Terminal", .id = "org.gnome.Terminal.desktop" } else null);
    }

    pub fn wait(self: *Opened, n: usize) !void {
        try test_pointer.spinUntil(Count{ .list = &self.urls, .n = n }, Count.reached);
    }

    pub const Count = struct {
        list: *const std.ArrayList([]u8),
        n: usize,
        pub fn reached(s: @This()) bool {
            return s.list.items.len >= s.n;
        }
    };
};

pub const Releases = struct {
    pub var failure: ?anyerror = null;
    pub var newest: []const u8 = fixture.release_newest;
    pub var from: install.From = .{};
    pub var wall_ms: i64 = 0;
    var asked: std.atomic.Value(u32) = .init(0);

    pub fn serve(win: *Window, version: []const u8) void {
        failure = null;
        newest = fixture.release_newest;
        from = .{};
        wall_ms = 1_797_405_120_000;
        asked.store(0, .release);
        win.update.deinit();
        win.update = .{ .alloc = win.alloc, .version = version, .feed = fixture.release_feed };
        win.update_fetch = fetch;
        win.wall = wall;
    }

    fn wall() i64 {
        return wall_ms;
    }

    fn fetch(_: []const u8) update.Answer {
        defer _ = asked.fetchAdd(1, .acq_rel);
        if (failure) |err| return .{ .location = err };
        return .{ .location = a.dupe(u8, newest), .replaceable = install.replaceable(from) };
    }

    pub fn dayLater(win: *Window) !void {
        wall_ms += update.day_ms;
        const due = if (win.update_timer != 0) c.g_main_context_find_source_by_id(null, win.update_timer) else null;
        c.g_source_set_ready_time(due orelse return error.TestNoRecheck, 0);
    }

    pub const Answered = struct {
        win: *Window,
        n: u32,

        pub fn reached(self: Answered) bool {
            return asked.load(.acquire) >= self.n and !self.win.update.checking;
        }
    };
};

pub fn rexOpen(other: *Rig, rig: *Rig, session: api.SessionId, block: api.BlockId, args: anytype) !void {
    try other.call("client.perform", .{ .client_id = rig.host().client_id.?, .action = "client.url.open", .args = args, .session_id = session, .block_id = block });
}

pub fn toastOf(win: *Window, key: desk_toasts.Key) ?desk_toasts.Toast {
    for (win.toasts.queue.items.items) |t| if (t.key.eql(key)) return t;
    return null;
}

/// The text of each label under root, root too, in order, up to texts.len:
/// the words a widget draws, a button's among them.
pub fn labelsOf(root: *c.GtkWidget, texts: [][]const u8, n: *usize) void {
    if (n.* == texts.len) return;
    if (c.g_type_check_instance_is_a(@ptrCast(root), c.gtk_label_get_type()) != 0) {
        texts[n.*] = std.mem.span(c.gtk_label_get_text(@ptrCast(root)));
        n.* += 1;
    }
    var child = c.gtk_widget_get_first_child(root);
    while (child) |ch| : (child = c.gtk_widget_get_next_sibling(ch)) labelsOf(ch, texts, n);
}

pub fn visibleDialog(w: *Window) ?*c.AdwDialog {
    return c.adw_window_get_visible_dialog(@ptrCast(w.settings.?.window));
}

pub fn dialogShown(w: *Window) bool {
    return visibleDialog(w) != null;
}

pub fn sheetGone(w: *Window) bool {
    return w.settings != null and visibleDialog(w) == null;
}

pub fn windowActive(window: *c.GtkWidget) bool {
    return c.gtk_window_is_active(@ptrCast(window)) != 0;
}

pub fn clickButton(pointer: test_pointer.Pointer, button: *c.GtkWidget) !void {
    const Away = struct {
        fn reached(w: *c.GtkWidget) bool {
            return c.gtk_widget_get_state_flags(w) & (c.GTK_STATE_FLAG_PRELIGHT | c.GTK_STATE_FLAG_ACTIVE) == 0;
        }
    };
    try pointer.moveOff();
    try test_pointer.spinUntil(button, Away.reached);
    try pointer.click(button);
}

pub fn quickClicks(pointer: test_pointer.Pointer, times: usize) !void {
    for (0..times) |_| {
        try pointer.press();
        try pointer.release();
        try framesPainted(pointer.window);
    }
}

pub fn openSheet(win: *Window, pointer: test_pointer.Pointer, button: *c.GtkWidget) !*c.GtkWidget {
    try clickButton(pointer, button);
    try test_pointer.spinUntil(win, dialogShown);
    return @ptrCast(@alignCast(visibleDialog(win).?));
}

pub fn says(root: *c.GtkWidget, text: []const u8) bool {
    if (c.gtk_widget_get_visible(root) == 0) return false;
    if (c.g_type_check_instance_is_a(@ptrCast(root), c.gtk_label_get_type()) != 0 and std.mem.eql(u8, std.mem.span(c.gtk_label_get_text(@ptrCast(root))), text)) return true;
    var child = c.gtk_widget_get_first_child(root);
    while (child) |ch| : (child = c.gtk_widget_get_next_sibling(ch)) if (says(ch, text)) return true;
    return false;
}

pub const Want = union(enum) {
    type: c.GType,
    class: [*:0]const u8,
    label: []const u8,
    button: []const u8,
    row: []const u8,
    item: []const u8,

    fn matches(want: Want, w: *c.GtkWidget) bool {
        switch (want) {
            .type => |gtype| return c.g_type_check_instance_is_a(@ptrCast(w), gtype) != 0,
            .class => |class| return c.gtk_widget_has_css_class(w, class) != 0,
            .label => |text| return matches(.{ .type = c.gtk_label_get_type() }, w) and reads(c.gtk_label_get_text(@ptrCast(w)), text),
            .button => |text| return matches(.{ .type = c.gtk_button_get_type() }, w) and reads(c.gtk_button_get_label(@ptrCast(w)), text),
            .row => |title| return matches(.{ .type = c.adw_action_row_get_type() }, w) and reads(c.adw_preferences_row_get_title(@ptrCast(w)), title),
            .item => |text| {
                if (!std.mem.eql(u8, std.mem.span(c.g_type_name_from_instance(@ptrCast(@alignCast(w)))), "GtkModelButton")) return false;
                var held: ?[*:0]u8 = null;
                c.g_object_get(@ptrCast(w), "text", &held, @as(?*anyopaque, null));
                defer c.g_free(held);
                return reads(held, text);
            },
        }
    }

    fn reads(words: ?[*:0]const u8, text: []const u8) bool {
        return if (words) |held| std.mem.eql(u8, std.mem.span(held), text) else false;
    }
};

pub fn find(root: *c.GtkWidget, want: Want) ?*c.GtkWidget {
    if (want.matches(root)) return root;
    var child = c.gtk_widget_get_first_child(root);
    while (child) |ch| : (child = c.gtk_widget_get_next_sibling(ch)) if (find(ch, want)) |w| return w;
    return null;
}

pub fn expectIconsShown(win: *Window) !void {
    const theme = c.gtk_icon_theme_get_for_display(c.gtk_widget_get_display(win.window)).?;
    for (win.menu_items[0..win.menu_len]) |item| {
        var buf: [96]u8 = undefined;
        const text = item.text(&buf);
        errdefer std.debug.print("the menu item {s}\n", .{text});
        const button = find(win.popovers.menu, .{ .item = text }) orelse return error.TestNoItem;
        const image = find(button, .{ .type = c.gtk_image_get_type() }) orelse return error.TestNoImage;
        try test_pointer.spinUntil(image, laid);
        try std.testing.expectEqualStrings(item.icon, std.mem.span(c.g_themed_icon_get_names(@ptrCast(c.gtk_image_get_gicon(@ptrCast(image))))[0]));
        try std.testing.expect(test_icons.resolves(theme, item.icon));
        const drawn = try boundsIn(image, button);
        const words = try boundsIn(find(button, .{ .label = text }) orelse return error.TestNoLabel, button);
        try std.testing.expectEqual(@as(f32, 8), words.origin.x - drawn.origin.x - drawn.size.width);
        if (item.choices.len == 0) continue;
        const at_right_end = c.gtk_widget_pick(button, @floatFromInt(c.gtk_widget_get_width(button) - 8), @floatFromInt(@divTrunc(c.gtk_widget_get_height(button), 2)), c.GTK_PICK_DEFAULT);
        try std.testing.expectEqualStrings("arrow", std.mem.span(c.gtk_widget_get_css_name(at_right_end)));
    }
}

pub fn scriptsRan(win: *Window) bool {
    return win.scripts.items.len == 0;
}

pub fn typingRested(win: *Window) bool {
    return win.keyless == .rested;
}

pub fn expectKeyboardNowhere(win: *Window) !void {
    try std.testing.expectEqual(@as(?*c.GtkWidget, null), c.gtk_window_get_focus(@ptrCast(win.window)));
}

pub const Focus = struct {
    win: *Window,
    block: api.BlockId,
    is: bool = true,
    pub fn reached(f: Focus) bool {
        const focused = f.win.tabs.focused orelse return false;
        return focused.eql(f.block) == f.is and f.win.tabs.frames.get(focused) != null;
    }
};

/// The pane's screen as its replica holds it, one line per row.
pub fn screenText(term: *TerminalWidget, out: []u8) []const u8 {
    const shared = term.pane.shared.lock();
    defer term.pane.shared.unlock();
    return viewportText(shared, out);
}

/// A drawn generation's viewport holds needle: the frame on screen shows it.
pub fn drawnHas(term: *TerminalWidget, needle: []const u8) bool {
    var buf: [64 * 1024]u8 = undefined;
    const shared = term.pane.shared.lock();
    defer term.pane.shared.unlock();
    if (shared.generation != term.stats.drawn_gen) return false;
    return std.mem.indexOf(u8, viewportText(shared, &buf), needle) != null;
}

pub fn viewportText(shared: *const @import("../term/pane.zig").Pane.Shared, out: []u8) []const u8 {
    const v = if (shared.viewport) |*held| held else return out[0..0];
    var w: std.Io.Writer = .fixed(out);
    const cells = v.visibleCells();
    for (0..v.rows) |row| {
        for (cells[row * v.cols ..][0..v.cols]) |*cell| if (cell.width != 0) w.writeAll(cell.text()) catch break;
        w.writeByte('\n') catch break;
    }
    return w.buffered();
}

pub fn count(term: *TerminalWidget, needle: []const u8) usize {
    var buf: [64 * 1024]u8 = undefined;
    return std.mem.count(u8, screenText(term, &buf), needle);
}

pub fn waitScreen(term: *TerminalWidget, needle: []const u8) !void {
    try waitCount(term, needle, 1);
}

pub fn waitCount(term: *TerminalWidget, needle: []const u8, n: usize) !void {
    const Seen = struct {
        term: *TerminalWidget,
        needle: []const u8,
        n: usize,
        fn reached(s: @This()) bool {
            return count(s.term, s.needle) >= s.n;
        }
    };
    test_pointer.spinUntil(Seen{ .term = term, .needle = needle, .n = n }, Seen.reached) catch |err| {
        var buf: [64 * 1024]u8 = undefined;
        std.debug.print("the pane never showed \"{s}\" {d} times; it shows:\n{s}\n", .{ needle, n, screenText(term, &buf) });
        return err;
    };
}

pub fn nextFrame(term: *TerminalWidget) !void {
    c.gtk_gl_area_queue_render(@ptrCast(term.area));
    try framesPainted(term.area);
}

/// Two frames painted on `widget`'s frame clock after a redraw is queued,
/// so a restyle has been drawn.
pub fn framesPainted(widget: *c.GtkWidget) !void {
    const Painted = struct {
        painted: u64 = 0,
        fn after(clock: *c.GdkFrameClock, data: ?*anyopaque) callconv(.c) void {
            const s: *@This() = @ptrCast(@alignCast(data.?));
            s.painted += 1;
            if (!s.reached()) c.gdk_frame_clock_request_phase(clock, c.GDK_FRAME_CLOCK_PHASE_PAINT);
        }
        fn reached(s: *@This()) bool {
            return s.painted >= 2;
        }
    };
    var painted: Painted = .{};
    const clock = c.gtk_widget_get_frame_clock(widget).?;
    const id = c.g_signal_connect_data(clock, "after-paint", @ptrCast(&Painted.after), &painted, null, 0);
    defer c.g_signal_handler_disconnect(clock, id);
    c.gtk_widget_queue_draw(widget);
    try test_pointer.spinUntil(&painted, Painted.reached);
}

pub fn fadesIn(widget: *c.GtkWidget) !bool {
    try std.testing.expect(c.gtk_widget_get_mapped(widget) != 0);
    const frame = firstFrame(widget) catch |err| return if (err == error.TestNoFrame) true else err;
    defer frame.deinit();
    var strongest: u8 = 0;
    var i: usize = 3;
    while (i < frame.bytes.len) : (i += 4) strongest = @max(strongest, frame.bytes[i]);
    return strongest < 200;
}

pub fn firstFrame(widget: *c.GtkWidget) !Pixels {
    const First = struct {
        widget: *c.GtkWidget,
        frame: ?anyerror!Pixels = null,
        fn painted(_: *c.GdkFrameClock, data: ?*anyopaque) callconv(.c) void {
            const s: *@This() = @ptrCast(@alignCast(data.?));
            if (s.frame == null) s.frame = Pixels.read(s.widget);
        }
        fn reached(s: *@This()) bool {
            return s.frame != null;
        }
    };
    var first: First = .{ .widget = widget };
    const clock = c.gtk_widget_get_frame_clock(widget).?;
    const id = c.g_signal_connect_data(clock, "after-paint", @ptrCast(&First.painted), &first, null, 0);
    defer c.g_signal_handler_disconnect(clock, id);
    try test_pointer.spinUntil(&first, First.reached);
    return first.frame.?;
}

pub fn animations(on: bool) void {
    c.g_object_set(c.gtk_settings_get_default(), "gtk-enable-animations", @as(c.gboolean, @intFromBool(on)), @as(?*anyopaque, null));
}

pub fn framesRest(win: *Window) !void {
    try restsOn(win.window, &win.frames.count);
}

pub fn restsOn(widget: *c.GtkWidget, frames: *const u64) !void {
    const rest_ms = 200;
    const Rest = struct {
        frames: *const u64,
        count: u64,
        since: u64,
        fn reached(s: *@This()) bool {
            const now = os.monotonicMs();
            if (s.count != s.frames.*) s.since = now;
            s.count = s.frames.*;
            return now - s.since >= rest_ms;
        }
    };
    var rest: Rest = .{ .frames = frames, .count = frames.*, .since = os.monotonicMs() };
    c.gtk_widget_queue_draw(widget);
    try test_pointer.spinUntilTimed(&rest, Rest.reached);
}

/// Counts the CSS styles GTK frees while it paints a frame. GTK settles
/// every style before the paint, and a widget's snapshot keeps its style,
/// unreferenced, while its children draw, then draws its outline from it
/// (gtk_widget_create_render_node): a style freed in the paint can be one
/// a widget is still drawing from. A style change made inside the paint,
/// CSS loaded by a pane's draw for instance, frees them.
pub const PaintFrees = struct {
    var painting = false;
    pub var freed: u32 = 0;
    const Finalize = *const fn ([*c]c.GObject) callconv(.c) void;
    const styles = [_][*:0]const u8{ "GtkCssStaticStyle", "GtkCssAnimatedStyle" };
    var kept: [styles.len]?struct { class: *c.GObjectClass, finalize: Finalize } = @splat(null);
    var hooks: [2]c.gulong = .{ 0, 0 };

    /// Starts counting, from none; GTK without its style class to watch
    /// is an error, not a count of none.
    pub fn start() !void {
        painting = false;
        freed = 0;
        if (c.g_type_from_name(styles[0]) == 0) return error.TestNoStyleClass;
        inline for (styles, 0..) |name, i| {
            const t = c.g_type_from_name(name);
            if (t != 0) {
                const class: *c.GObjectClass = @ptrCast(@alignCast(c.g_type_class_ref(t).?));
                kept[i] = .{ .class = class, .finalize = class.finalize.? };
                class.finalize = &Hook(i).finalize;
            }
        }
        hooks = .{
            c.g_signal_add_emission_hook(signal("paint"), 0, @ptrCast(&paint), null, null),
            c.g_signal_add_emission_hook(signal("after-paint"), 0, @ptrCast(&afterPaint), null, null),
        };
    }

    /// Stops counting; again does nothing.
    pub fn stop() void {
        if (hooks[0] == 0) return;
        c.g_signal_remove_emission_hook(signal("paint"), hooks[0]);
        c.g_signal_remove_emission_hook(signal("after-paint"), hooks[1]);
        hooks = .{ 0, 0 };
        painting = false;
        for (&kept) |*held| if (held.*) |k| {
            k.class.finalize = k.finalize;
            c.g_type_class_unref(k.class);
            held.* = null;
        };
    }

    fn signal(name: [*:0]const u8) c.guint {
        return c.g_signal_lookup(name, c.gdk_frame_clock_get_type());
    }

    fn Hook(comptime i: usize) type {
        return struct {
            fn finalize(object: [*c]c.GObject) callconv(.c) void {
                if (painting) freed += 1;
                kept[i].?.finalize(object);
            }
        };
    }

    fn paint(_: ?*c.GSignalInvocationHint, _: c.guint, _: ?*const c.GValue, _: ?*anyopaque) callconv(.c) c.gboolean {
        painting = true;
        return 1;
    }

    fn afterPaint(_: ?*c.GSignalInvocationHint, _: c.guint, _: ?*const c.GValue, _: ?*anyopaque) callconv(.c) c.gboolean {
        painting = false;
        return 1;
    }
};

pub const Pixels = struct {
    texture: *c.GdkTexture,
    bytes: []u8,
    width: usize,
    height: usize,

    pub fn read(widget: *c.GtkWidget) !Pixels {
        return over(null, widget);
    }

    pub fn over(ground: ?u24, widget: *c.GtkWidget) !Pixels {
        const paintable = c.gtk_widget_paintable_new(widget).?;
        defer g.unref(paintable);
        const width: f32 = @floatFromInt(c.gdk_paintable_get_intrinsic_width(@ptrCast(paintable)));
        const height: f32 = @floatFromInt(c.gdk_paintable_get_intrinsic_height(@ptrCast(paintable)));
        const viewport: c.graphene_rect_t = .{ .origin = .{ .x = 0, .y = 0 }, .size = .{ .width = width, .height = height } };
        const snapshot = c.gtk_snapshot_new().?;
        if (ground) |color| c.gtk_snapshot_append_color(snapshot, &rgbaOf(color), &viewport);
        c.gdk_paintable_snapshot(@ptrCast(paintable), @ptrCast(snapshot), width, height);
        const node = c.gtk_snapshot_free_to_node(snapshot) orelse return error.TestNoFrame;
        defer c.gsk_render_node_unref(node);
        const renderer = c.gtk_native_get_renderer(c.gtk_widget_get_native(widget)).?;
        const texture = c.gsk_renderer_render_texture(renderer, node, &viewport).?;
        errdefer g.unref(texture);
        const w: usize = @intCast(c.gdk_texture_get_width(texture));
        const h: usize = @intCast(c.gdk_texture_get_height(texture));
        const bytes = try a.alloc(u8, w * h * 4);
        c.gdk_texture_download(texture, bytes.ptr, w * 4);
        return .{ .texture = texture, .bytes = bytes, .width = w, .height = h };
    }

    pub fn deinit(self: Pixels) void {
        a.free(self.bytes);
        g.unref(self.texture);
    }

    /// The colour at (x, y), as 0xRRGGBB; GDK's download is blue, green,
    /// red, alpha.
    pub fn at(self: Pixels, x: usize, y: usize) u24 {
        const i = (y * self.width + x) * 4;
        return @as(u24, self.bytes[i + 2]) << 16 | @as(u24, self.bytes[i + 1]) << 8 | self.bytes[i];
    }

    /// Saves the frame under GUI_CAPTURE_DIR, when set: for the eye only.
    pub fn capture(self: Pixels, name: []const u8) !void {
        const dir = os.getenv("GUI_CAPTURE_DIR") orelse return;
        var path_buf: [1024]u8 = undefined;
        const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ std.mem.span(dir), name }, 0);
        if (c.gdk_texture_save_to_png(self.texture, path.ptr) == 0) return error.TestFrameNotSaved;
    }

    /// Saves the frame `widget` draws under GUI_CAPTURE_DIR, when set, read
    /// only then: for the eye only, never asserted.
    pub fn save(widget: *c.GtkWidget, name: []const u8) !void {
        if (os.getenv("GUI_CAPTURE_DIR") == null) return;
        const frame = try read(widget);
        defer frame.deinit();
        try frame.capture(name);
    }
};

const LogMark = struct {
    path: [:0]const u8,
    mark: []const u8,
    text: ?[]u8 = null,

    fn reached(self: *LogMark) bool {
        var contents: [*c]u8 = null;
        var len: usize = 0;
        if (c.g_file_get_contents(self.path.ptr, &contents, &len, null) == 0) return false;
        const found = std.mem.indexOf(u8, contents[0..len], self.mark) != null;
        if (found) self.text = contents[0..len] else c.g_free(contents);
        return found;
    }
};

fn logText() ![]u8 {
    const dir = std.mem.span(os.getenv("XDG_STATE_HOME") orelse return error.TestNoStateHome);
    var path_buf: [1024]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/nom/nom.log", .{dir}, 0);
    var mark_buf: [64]u8 = undefined;
    const pushed_ns = os.monotonicNs();
    log.kept(.main, "test-mark", "ns={d}", .{pushed_ns});
    var wanted: LogMark = .{ .path = path, .mark = try std.fmt.bufPrint(&mark_buf, "test-mark ns={d}\n", .{pushed_ns}) };
    try test_pointer.spinUntilTimed(&wanted, LogMark.reached);
    return wanted.text.?;
}

pub fn logHas(needle: []const u8) !bool {
    return (try logCount(needle)) > 0;
}

pub fn logCount(needle: []const u8) !usize {
    const text = try logText();
    defer c.g_free(text.ptr);
    return std.mem.count(u8, text, needle);
}

/// Whether a colour a frame drew is the one wanted, each channel within 16.
pub fn near(got: u24, want: u24) bool {
    return within(got, want, 16);
}

pub fn within(got: u24, want: u24, levels: u32) bool {
    inline for (.{ 16, 8, 0 }) |shift| {
        const x: i32 = @intCast((got >> shift) & 0xff);
        const y: i32 = @intCast((want >> shift) & 0xff);
        if (@abs(x - y) > levels) return false;
    }
    return true;
}

pub fn logOf(block: anytype, out: *std.ArrayList(u8)) !void {
    const text = try logText();
    defer c.g_free(text.ptr);
    var id_buf: [64]u8 = undefined;
    const id = try std.fmt.bufPrint(&id_buf, "block={f}", .{block});
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| if (std.mem.indexOf(u8, line, id) != null) {
        try out.appendSlice(a, line);
        try out.append(a, '\n');
    };
}

/// Prints what each mode asks for, then reads raw and prints each read as
/// got b'...', until a q. The screen is cleared first, so no prompt shows.
const probe_source =
    \\import os, sys, termios, tty
    \\mode = sys.argv[1]
    \\out = sys.stdout
    \\saved = termios.tcgetattr(0)
    \\tty.setraw(0)
    \\out.write('\x1b[?1049h' if 'alt' in mode else '')
    \\out.write('\x1b[2J\x1b[H')
    \\out.write('\x1b[?1002h\x1b[?1006h' if 'track' in mode else '')
    \\out.write('\x1b[?1004h' if 'focus' in mode else '')
    \\out.write('\x1b[>8u' if 'kitty' in mode else '')
    \\out.write('\x1b[41m\x1b[2J\x1b[999H\x1b[0m\x1b[2K\x1b[H\x1b[41m' if 'flood' in mode else '')
    \\out.write('\x1b[41m' + ' ' * 8 + '\x1b[0m\r\n' if 'paint' in mode else '')
    \\out.write('\x1b[999H\x1b[41m' + ('\x1b[K' if 'full' in mode else ' ' * 8) + '\x1b[0m\x1b[H' if 'low' in mode else '')
    \\out.write('\x1b]11;rgb:20/80/40\x07' if 'bg' in mode else '')
    \\if 'image' in mode:
    \\    out.write('\u2588\r')
    \\    out.write('\x1b_Ga=T,i=7,f=32,s=4,v=4,c=2,r=1,z=0,C=1;/wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//wAA/w==\x1b\\')
    \\    out.write('\r\n\u2588\r')
    \\    out.write('\x1b_Ga=T,f=100,c=2,r=1,z=-1,C=1;iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC\x1b\\')
    \\    out.write('\x1b[4G\uf5ee\x1b[6G\N{WHITE HEAVY CHECK MARK}\r\n\r\n')
    \\out.write('match one\r\nmatch two\r\nmatch three\r\n' if 'find' in mode else '')
    \\out.write('\x1b]8;;https://example.org/osc\x1b\\osc-link\x1b]8;;\x1b\\ \x1b]8;;ssh://example.invalid/\x1b\\ssh-link\x1b]8;;\x1b\\ /tmp/nom-probe-file\r\n' if 'link' in mode else '')
    \\for q in (['\x1b]11;?\x07', '\x1b]4;1;?\x07'] if 'ask' in mode else []):
    \\    out.write(q)
    \\    out.flush()
    \\    r = b''
    \\    while not r.endswith((b'\x07', b'\x1b\\')): r += os.read(0, 1024)
    \\    out.write(r.decode().strip('\x1b]\x07\\') + '\r\n')
    \\if 'logo' in mode:
    \\    logo = [[0x20, 0x2590, 0x259b, 0x2588, 0x2588, 0x2588, 0x259c, 0x258c], [0x259d, 0x259c, 0x2588, 0x2588, 0x2588, 0x2588, 0x2588, 0x259b, 0x2598], [0x20, 0x20, 0x2598, 0x2598, 0x20, 0x259d, 0x259d]]
    \\    out.write(''.join(''.join(map(chr, line)) + '\r\n' for line in logo))
    \\out.write('probe ' + mode + ' ready\r\n')
    \\out.flush()
    \\while True:
    \\    b = os.read(0, 1024)
    \\    if not b or b == b'q': break
    \\    if 'image' in mode and b == b'd':
    \\        out.write('\x1b_Ga=d,d=A\x1b\\')
    \\    elif 'image' in mode and b == b'p':
    \\        out.write('\x1b7\x1b[6;1H\x1b_Ga=T,U=1,i=9,f=32,s=4,v=4,c=2,r=1,q=2;/wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD///8A////AP///wD//w==\x1b\\\x1b[38;5;9m\U0010EEEE\u0305\u0305\U0010EEEE\u0305\u030D\x1b[0m\x1b8')
    \\    elif 'image' in mode and b == b'r':
    \\        out.write('\x1b7\x1b[H\x1b_Ga=T,i=7,f=32,s=4,v=4,c=2,r=1,z=0,C=1;AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//wAA//8AAP//AAD//w==\x1b\\\x1b8')
    \\    else:
    \\        out.write('got ' + repr(b) + '\r\n')
    \\    out.flush()
    \\out.write('\x1b[<u' if 'kitty' in mode else '')
    \\out.write('\x1b[?1002l\x1b[?1006l\x1b[?1004l\x1b[?1049l')
    \\out.write('\x1b]111\x07' if 'bg' in mode else '')
    \\out.write('probe done\r\n')
    \\out.flush()
    \\termios.tcsetattr(0, termios.TCSAFLUSH, saved)
    \\
;

/// Whether a toplevel of type `t` is on screen: a dialog GTK opened.
pub fn toplevelShown(t: c.GType) bool {
    const list = c.gtk_window_get_toplevels();
    for (0..c.g_list_model_get_n_items(list)) |i| {
        const w: *c.GtkWidget = @ptrCast(@alignCast(c.g_list_model_get_item(list, @intCast(i)).?));
        defer g.unref(w);
        if (c.g_type_check_instance_is_a(@ptrCast(w), t) != 0 and c.gtk_widget_get_visible(w) != 0) return true;
    }
    return false;
}
