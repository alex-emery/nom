//! The connection's window tests on the launcher's throwaway rex hosts: a host behind TLS, the release check's GET over TLS, a host that can't be reached, its popover's Retry and the toast of a host added from the window, Disconnect and Connect Host and the group that counts the disconnected, Edit Host, a cut link's pane notice and the host row's marks, the waits a cut ends, a login ssh waits on, a question from ssh and where its answer isn't kept, Start Rex Server, and a failed call's toast.
const std = @import("std");
const os = @import("../os.zig");
const g = @import("gobject.zig");
const c = g.c;
const test_store = @import("../desk/test_store.zig");
const test_pointer = @import("test_pointer.zig");
const test_rig = @import("test_rig.zig");
const popover_test = @import("popover_test.zig");
const pane_test = @import("pane_display_test.zig");
const keys_test = @import("keys_display_test.zig");
const test_keyboard = @import("test_keyboard.zig");
const transfer_test = @import("transfer_display_test.zig");
const audio_test = @import("audio_test.zig");
const Rig = test_rig.Rig;
const store_mod = @import("../desk/store.zig");
const hosts = @import("../desk/hosts.zig");
const rows = @import("../desk/rows.zig");
const notify = @import("../desk/notify.zig");
const Window = @import("window.zig").Window;
const settings_hosts = @import("settings_hosts.zig");
const proc = @import("child.zig");
const Settings = @import("settings.zig").Settings;
const prefs = @import("../desk/prefs.zig");
const endpoint = @import("../rex/endpoint.zig");
const rex_host = @import("../rex/host.zig");
const ssh_tunnel = @import("../rex/ssh_tunnel.zig");
const api = @import("../rex/api.zig");
const forward = @import("../rex/forward.zig");
const release = @import("../release.zig");
const install = @import("../install.zig");
const signature = @import("../desk/signature.zig");
const update = @import("../desk/update.zig");
const test_install = @import("../test_install.zig");
const Guarded = @import("../guarded.zig").Guarded;
const settings_update = @import("settings_update.zig");
const toasts_ui = @import("toasts.zig");
const desktop_notification = @import("desktop_notification.zig");
const fixture = @import("../desk/fixture.zig");
const build_options = @import("build_options");

const testing = std.testing;

const Proxy = struct {
    helper: test_pointer.Helper,
    port: u16,

    fn start(script: []const u8, args: []const [:0]const u8) !Proxy {
        const dir = std.mem.span(os.getenv("NOM_GUI_TEST_HELPERS") orelse return error.TestNoHelpers);
        var path_buf: [1024]u8 = undefined;
        const path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/{s}", .{ dir, script }, 0);
        var argv: [8:null]?[*:0]const u8 = @splat(null);
        argv[0] = "python3";
        argv[1] = "-I";
        argv[2] = "-B";
        argv[3] = path.ptr;
        for (args, 0..) |arg, i| argv[4 + i] = arg.ptr;
        var first: [16]u8 = undefined;
        const helper, const port = try test_pointer.Helper.start(&argv, &first);
        errdefer helper.stop();
        return .{ .helper = helper, .port = try std.fmt.parseInt(u16, port, 10) };
    }

    fn say(self: Proxy, line: []const u8) !void {
        try self.helper.say(line, "ok");
    }

    fn dials(self: Proxy) !u32 {
        var buf: [16]u8 = undefined;
        return std.fmt.parseInt(u32, try self.helper.ask("dials\n", &buf), 10);
    }
};

const env = test_rig.env;
const clickButton = test_rig.clickButton;
const openSheet = test_rig.openSheet;
const TerminalWidget = @import("terminal_widget.zig").TerminalWidget;

const close_budget_ns = 500 * std.time.ns_per_ms;

fn addHost(rig: *Rig, name: []const u8, address: []const u8) !*store_mod.Host {
    return rig.store.addHost(name, "", (try endpoint.parse(address)).tries(), .{});
}

test "a host behind TLS is reached and its pane draws, and a Retry while it is up doesn't cut a send it is slow to take; a forward from it listens; a certificate for another name keeps it down for a TLS reason" {
    const rig = try Rig.open("");
    var proxy: ?Proxy = null;
    defer {
        rig.close();
        if (proxy) |p| p.helper.stop();
    }
    const win = rig.win.?;
    proxy = try Proxy.start("tls_proxy.py", &.{ try env("NOM_GUI_TEST_TLS_CERT"), try env("NOM_GUI_TEST_TLS_KEY"), try env("NOM_GUI_TEST_REX2") });
    var address: [64]u8 = undefined;
    const secure = try addHost(rig, "secure", try std.fmt.bufPrint(&address, "https://localhost:{d}", .{proxy.?.port}));
    try rig.until(.{ .host_up = secure });
    try testing.expect(secure.dialTry().tcp.tls);
    const sid = try rig.sessionOn(secure, "tls-test");
    try rig.showDrawn(secure, sid);
    try testing.expect(rig.findPane(sid, null, false).?.pane.dial.tcp.tls);
    try proxy.?.say("full\n");
    secure.link.retryNow(.by_person);
    const long: [900 << 10]u8 = @splat('1');
    for (0..9) |_| _ = secure.link.send("fill", &long);

    const other = try addHost(rig, "other-name", try std.fmt.bufPrint(&address, "https://127.0.0.1:{d}", .{proxy.?.port}));
    try rig.until(.{ .host_down = other });
    try testing.expectEqual(rex_host.DownReason.tls, other.conn.down.reason);
    try testing.expect(!other.ever_up);

    win.showSession(secure, sid);
    win.run(.{ .action = .forward_port });
    try testing.expect(win.palette.open);
    test_rig.enterText(win, "9");
    try rig.until(.{ .listening = win });
    try testing.expectEqualStrings("localhost:9", win.fwd.children.items[0].target);

    const hold = try rig.sessionOn(secure, "tls-hold");
    try rig.showDrawn(secure, hold);
    try testing.expectEqual(@as(u64, 0), test_rig.downs(secure));

    const stuck = rig.findPane(hold, null, false).?;
    try proxy.?.say("hold\n");
    try test_pointer.spinUntilTimed(stuck, Draining.reached);
    const closing_at = os.monotonicNs();
    win.showSession(secure, sid);
    try test_pointer.spinUntil(Closed{ .rig = rig, .sid = hold }, Closed.reached);
    try testing.expect(os.monotonicNs() - closing_at < close_budget_ns);
    try testing.expect(!try test_rig.logHas("close err="));
}

test "an ssh host that asks a password is reached through its tunnel and its pane draws, and after that one answer Forward Port, a localhost link and a sign-in link each open; a link that drops twice and one that freezes come back with nothing asked, as the same client, a forward going on in its own child on its own port, a sign-in's forward refused before them opened by its Try Again after them, and a code asked after that goes to the sign-in box; a link clicked with no tunnel open says the host isn't connected; a host added with no server running has one started there and comes up; one whose server can't start says so in its popover, with where to look; a host ssh can't log in to says so at its first try and isn't tried again, and a network change dials it no more, though it dials the one whose server couldn't start; Disconnect Host and closing the window leave no forward's block and no tunnel behind" {
    defer rex_host.clock_state.ahead_ms.store(0, .monotonic);
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    var opened: test_rig.Opened = .{};
    opened.installLinks(win);
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const runtime = try std.Io.Dir.cwd().openDir(os.io(), try env("XDG_RUNTIME_DIR"), .{});
    defer runtime.close(os.io());
    defer runtime.deleteFile(os.io(), "ssh-answers-rex2") catch {};
    var file: LoginFile = .{};
    defer file.remove();
    try file.write("rex2", "ask \"nom-test@rex2.invalid's password: \"\npass\n");
    try rig.until(.{ .hosts_read = rig.host() });
    const h = try listSsh(rig, "far", "ssh://nom-test@rex2.invalid");
    var h_listed = try Listed.init(h);
    defer h_listed.remove(rig);
    try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .password }, Asks.reached);
    try pressPill(win, pointer, h);
    var secret_buf: [14]u8 = undefined;
    const secret = randomWord(&secret_buf);
    try typeSecret(rig, secret);
    try rig.keyboard().press("enter");
    try rig.until(.{ .host_up = h });
    const sid = try rig.sessionOn(h, "ssh-test");
    try rig.showDrawn(h, sid);

    const term = rig.findPane(sid, null, false).?;
    const block = term.pane.block;
    var dir_buf: [512]u8 = undefined;
    var line_buf: [2048]u8 = undefined;
    _ = h.blockCall("com.superlogical.terminal.write", sid, block, .{ .data = try transfer_test.serveLinks(&line_buf, try transfer_test.servedDir(&dir_buf)) }, .none);
    try test_rig.waitScreen(term, "http://localhost:");
    const beside = try transfer_test.linkPort(term, "http://127.0.0.2:");
    const back = try transfer_test.printedPort(term, "back ");

    var typed_buf: [32]u8 = undefined;
    const typed_target = try std.fmt.bufPrintSentinel(&typed_buf, "127.0.0.2:{d}", .{beside}, 0);
    win.run(.{ .action = .forward_port });
    test_rig.enterText(win, typed_target);
    try rig.until(.{ .listening = win });
    const typed_pid = win.fwd.children.items[0].pid;
    const typed: transfer_test.Serves = .{ .port = win.fwd.children.items[0].port.? };
    try testing.expect(typed.reached());

    try transfer_test.ctrlClickOn(rig.keyboard(), pointer, term, "http://localhost:");
    try opened.wait(1);
    const linked: transfer_test.Serves = .{ .port = forward.listenPort(opened.urls.items[0]).? };
    try testing.expect(linked.reached());

    const other = try Rig.openClient(try env("NOM_GUI_TEST_REX2"));
    defer other.close();
    try transfer_test.portListed(other, sid, block, back);
    var auth_buf: [200]u8 = undefined;
    const auth = try transfer_test.signInUrl(&auth_buf, back);
    try test_rig.rexOpen(other, h, sid, block, .{ .url = auth, .forward = .{ .port = back, .host = "localhost", .address = "127.0.0.2" } });
    try opened.wait(2);
    try testing.expectEqualStrings(auth, opened.urls.items[1]);
    const signed_in: transfer_test.Serves = .{ .port = back };
    try testing.expect(signed_in.reached());
    try (Answers{ .label = "rex2", .answers = &.{secret} }).expect();

    var taken = try (try std.Io.net.IpAddress.parseIp4("127.0.0.2", 0)).listen(os.io(), .{});
    const taken_port = taken.socket.address.getPort();
    var refused_buf: [200]u8 = undefined;
    const refused: transfer_test.SignInTold = .{ .win = win, .url = try transfer_test.signInUrl(&refused_buf, taken_port) };
    {
        defer taken.deinit(os.io());
        try test_rig.rexOpen(other, h, sid, block, .{ .url = refused.url, .forward = .{ .port = taken_port, .host = "127.0.0.2" } });
        try test_pointer.spinUntil(refused, transfer_test.SignInTold.reached);
    }

    try file.write("rex2", "again\nask \"nom-test@rex2.invalid's password: \"\npass\n");
    const client = h.client_id;
    for ([_]enum { reset, reset_again, frozen }{ .reset, .reset_again, .frozen }) |drop| {
        errdefer std.debug.print("{t}\n", .{drop});
        const up_gen = h.link.up_gen.?;
        if (drop == .frozen) {
            try signalTunnel("rex2", .USR1);
            for (0..10) |_| {
                h.link.pingNow();
                try test_rig.framesPainted(win.window);
                _ = rex_host.clock_state.ahead_ms.fetchAdd(rex_host.Keepalive.answer_ms, .monotonic);
                h.link.pingNow();
                try test_rig.framesPainted(win.window);
                if (h.conn == .down) break;
            }
            try rig.until(.{ .host_down = h });
            try testing.expectEqual(rex_host.DownReason.timed_out, h.conn.down.reason);
        } else try signalTunnel("rex2", .TERM);
        try rig.until(.{ .up_again = .{ .host = h, .from = up_gen } });
        try testing.expect(h.link.resumed);
        try testing.expectEqualDeep(client, h.client_id);
        try test_pointer.spinUntilTimed(rig.findPane(sid, null, false).?, Streaming.reached);
        try test_pointer.spinUntilTimed(typed, transfer_test.Serves.reached);
        try testing.expect(win.fwd.findPid(typed_pid) != null);
        try testing.expectEqual(@as(u32, 1), h.link.line.questions);
    }
    try (Answers{ .label = "rex2", .answers = &@as([4][]const u8, @splat(secret)) }).expect();
    try pointer.click((win.toasts.rowOf(refused.find().?.key) orelse return error.TestNoNotice).buttons[0]);
    try opened.wait(3);
    try testing.expectEqualStrings(refused.url, opened.urls.items[2]);
    try testing.expectEqual(@as(u32, 1), h.link.line.questions);

    const before_code = h.link.up_gen.?;
    try file.write("rex2", "again\nask \"(nom-test@rex2.invalid) Verification code: \"\npass\n");
    try signalTunnel("rex2", .TERM);
    try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .server }, Asks.reached);
    try pressPill(win, pointer, h);
    try typeSecret(rig, secret);
    try rig.keyboard().press("enter");
    try rig.until(.{ .up_again = .{ .host = h, .from = before_code } });
    try (Answers{ .label = "rex2", .answers = &@as([5][]const u8, @splat(secret)) }).expect();

    try file.write("rex2", "again\nWaiting.\n");
    const from = h.link.up_gen.?;
    try signalTunnel("rex2", .TERM);
    try test_pointer.spinUntilTimed(h, TunnelGone.reached);
    const unheard = win.forward_failures + 1;
    try transfer_test.ctrlClickOn(rig.keyboard(), pointer, rig.findPane(sid, null, false).?, "http://127.0.0.2:");
    var title_buf: [96]u8 = undefined;
    _ = try rig.expectToast(.{ .forward_failed = unheard }, try std.fmt.bufPrint(&title_buf, "Couldn’t open localhost:{d} from far", .{beside}), "nom was connecting this computer to that page on far, but far isn’t connected. Ctrl+click it to try again.");
    try file.write("rex2", "again\nWaiting.\npass\n");
    try rig.until(.{ .up_again = .{ .host = h, .from = from } });
    try file.write("rex2", "Waiting.\npass\n");

    for ([_][:0]const u8{ "ssh://nom-test@idle.invalid", "ssh://nom-test@startfail.invalid" }) |address| {
        win.run(.{ .action = .host_add });
        test_rig.enterText(win, address);
    }
    try rig.until(.{ .host_named = "idle.invalid" });
    const idle = rig.hostNamed("idle.invalid").?;
    var idle_listed = try Listed.init(idle);
    defer idle_listed.remove(rig);
    try rig.until(.{ .host_named = "startfail.invalid" });
    const broken = rig.hostNamed("startfail.invalid").?;
    var broken_listed = try Listed.init(broken);
    defer broken_listed.remove(rig);
    try rig.until(.{ .host_up = idle });
    try rig.showDrawn(idle, try rig.sessionOn(idle, "started"));
    try rig.until(.{ .host_failed = broken });
    const body = try openTrouble(win, pointer, broken);
    try testing.expect(test_rig.says(body, "Rex isn\u{2019}t running on startfail.invalid, and nom couldn\u{2019}t start it. Run \u{201c}rex server start\u{201d} there to see why, then retry."));
    try testing.expect(test_rig.says(body, hosts.keeps_trying));

    const locked = try addHost(rig, "locked", "ssh://nom-test@auth.invalid");
    try rig.until(.{ .host_failed = locked });
    try testing.expectEqual(rex_host.DownReason.ssh_login, locked.conn.down.reason);
    const broken_from = test_rig.downs(broken);
    Window.woke(win, false);
    try testing.expect(Trying.reached(broken));
    try testing.expect(!Trying.reached(locked));
    try rig.until(.{ .attempted = .{ .host = broken, .from = broken_from } });
    try testing.expectEqual(@as(u64, 1), test_rig.downs(locked));

    for ([_]transfer_test.Serves{ typed, linked, signed_in }) |forwarded| try test_pointer.spinUntilTimed(forwarded, transfer_test.Serves.reached);
    try testing.expect(try other.answerHas("session.list_blocks", .{ .session_id = sid }, api.tunnel_creator));
    try holdForwards(win);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    win.run(.{ .action = .host_disconnect, .host = "far" });
    try test_pointer.spinUntilTimed(h, Rests.reached);
    try testing.expectEqual(@as(usize, 0), try childrenHolding(arena.allocator(), std.os.linux.getpid(), "cmdline", "nom-test@rex2.invalid"));
    try testing.expect(!try other.answerHas("session.list_blocks", .{ .session_id = sid }, api.tunnel_creator));

    h_listed.remove(rig);
    idle_listed.remove(rig);
    broken_listed.remove(rig);
    const again = try addHost(rig, "again", "ssh://nom-test@rex2.invalid");
    try rig.until(.{ .host_up = again });
    try rig.showDrawn(again, sid);
    win.run(.{ .action = .forward_port });
    test_rig.enterText(win, typed_target);
    try rig.until(.{ .listening = win });
    try testing.expect(try other.answerHas("session.list_blocks", .{ .session_id = sid }, api.tunnel_creator));
    try holdForwards(win);
    rig.close();
    try testing.expectEqual(@as(usize, 0), try childrenHolding(arena.allocator(), std.os.linux.getpid(), "cmdline", "ssh-tunnel"));
    try testing.expect(!try other.answerHas("session.list_blocks", .{ .session_id = sid }, api.tunnel_creator));
}

const login_link = "https://login.tailscale.com/a/example";
const login_line = "Tailscale SSH requires an additional check.";
const login_text = "# " ++ login_line ++ "\n# To authenticate, visit: " ++ login_link;

const LoginFile = struct {
    path_buf: [512]u8 = undefined,
    path: []const u8 = "",

    fn write(self: *LoginFile, label: []const u8, text: []const u8) !void {
        self.path = try std.fmt.bufPrint(&self.path_buf, "{s}/ssh-login-{s}", .{ try env("XDG_RUNTIME_DIR"), label });
        try test_rig.writeFile(self.path, text);
    }

    fn remove(self: *LoginFile) void {
        std.Io.Dir.cwd().deleteFile(os.io(), self.path) catch {};
    }
};

const LoginText = struct {
    h: *store_mod.Host,
    text: ?[]const u8,

    fn reached(s: LoginText) bool {
        const login = s.h.login orelse return s.text == null;
        return if (s.text) |text| std.mem.eql(u8, login.text, text) else false;
    }
};

test "a login ssh waits on: its first two seconds show nothing but the row's spinner, whose press opens the box; then a notice and the host's page say what it waits for, each with Details…; the box shows ssh's text and its link whole, later text joins it while it is open and keeps the picked link picked, or none once that link has gone, Return opens the picked one, Ctrl+Shift+Alt+C copies the first, and closing the box or the notice leaves the login waiting; the notice is hidden while the box is open and comes back once it is left, and later text doesn't bring back one that was closed; logged in, the host comes up and the box closes; a refused one says it didn't finish, and a disconnect takes the box and the notice; a login that starts while a box signs in takes the box over once its notice is due, no row picked, and so does a question ssh then asks; nom.log holds the login's steps and none of ssh's text" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    var opened: test_rig.Opened = .{};
    opened.installLinks(win);
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try rig.until(.{ .hosts_read = rig.host() });
    var clock: test_store.FakeNs = .{ .ns = 1000 * std.time.ns_per_s };
    const runtime = try std.Io.Dir.cwd().openDir(os.io(), try env("XDG_RUNTIME_DIR"), .{});
    defer runtime.close(os.io());
    try runtime.symLink(os.io(), "rex2", "studio", .{});
    defer runtime.deleteFile(os.io(), "studio") catch {};
    var file: LoginFile = .{};
    try file.write("studio", login_text ++ "\n");
    defer file.remove();
    rig.store.clock = .{ .ctx = &clock, .func = test_store.FakeNs.read };
    defer rig.store.clock = .{};

    const h = try listSsh(rig, "studio", "ssh://nom-test@studio.invalid");
    var h_listed = try Listed.init(h);
    defer h_listed.remove(rig);
    const notice: @import("../desk/toasts.zig").Key = .{ .host_waiting = h.handle };
    win.place.leave();
    win.place.saved_host = h.key;
    try test_pointer.spinUntilTimed(LoginText{ .h = h, .text = login_text }, LoginText.reached);
    clock.ns += 2 * std.time.ns_per_s - 1;
    win.pump();
    win.refresh();
    try testing.expect(test_rig.toastOf(win, notice) == null);
    try testing.expect(c.gtk_widget_get_visible(win.status_details) == 0);
    try expectDialling(win, h);
    var activations: test_rig.Activations = .{};
    activations.watch(win.sidebar.list);
    try pointer.click(win.sidebar.cells.get(rows.hostKey(h)).?.lead.?.cell);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try testing.expect(test_rig.says(win.palette.root, login_text));
    try rig.keyboard().press("escape");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try testing.expect(h.login != null);
    try testing.expectEqual(@as(u32, 0), activations.count);

    clock.ns += 1;
    win.pump();
    const shown = try rig.expectToast(notice, "studio", login_line);
    try testing.expectEqualStrings("Details\u{2026}", shown.buttons[0].?.label);
    try expectPage(win, "Connecting to studio", login_line);
    try testing.expect(c.adw_status_page_get_paintable(@ptrCast(win.status)) != null);
    try testing.expect(c.gtk_widget_get_visible(win.status_retry) == 0);
    try expectDialling(win, h);

    try clickButton(pointer, win.toasts.rowOf(notice).?.buttons[0]);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try testing.expect(test_rig.toastOf(win, notice) == null);
    try testing.expect(c.gtk_widget_get_mapped(win.palette.entry) == 0);
    for ([_][]const u8{ "studio", "This Host Is Waiting", login_text, "Open login.tailscale.com", login_link, "Copy Link", "Return", "Ctrl+Shift+Alt+C" }) |text| {
        errdefer std.debug.print("the box lacks {s}\n", .{text});
        try testing.expect(test_rig.says(win.palette.root, text));
    }
    try testing.expectEqual(@as(usize, 0), opened.urls.items.len);
    try rig.keyboard().typeText("x");
    const long_link = "https://login.example/" ++ @as([178]u8, @splat('b'));
    const later = "# Or: " ++ long_link;
    try file.write("studio", login_text ++ "\n" ++ later ++ "\n");
    try test_pointer.spinUntilTimed(LoginText{ .h = h, .text = login_text ++ "\n" ++ later }, LoginText.reached);
    try testing.expect(test_rig.says(win.palette.root, login_text ++ "\n" ++ later));
    try testing.expectEqualStrings("", g.editableText(win.palette.entry));
    try testing.expect(c.gtk_widget_get_mapped(win.palette.entry) == 0);
    const whole = c.gtk_label_get_layout(@ptrCast(test_rig.find(win.palette.list, .{ .label = long_link }).?)).?;
    try test_rig.framesPainted(win.window);
    try testing.expect(c.pango_layout_is_ellipsized(whole) == 0);
    try testing.expect(c.pango_layout_get_line_count(whole) > 1);
    try testing.expectEqual(c.pango_layout_get_character_count(whole), glyphsIn(whole));
    win.commit("keyboard.vim_motions", true);
    for ([_][]const u8{ "down", "ctrl+j", "ctrl+j", "ctrl+k", "up", "down", "x" }, [_]usize{ 1, 2, 3, 2, 1, 2, 2 }) |key, row| {
        errdefer std.debug.print("after {s}\n", .{key});
        try rig.keyboard().press(key);
        try test_rig.framesPainted(win.window);
        try testing.expectEqual(@as(?usize, row), win.palette.selected());
    }
    const last = "# Still open.";
    try file.write("studio", login_text ++ "\n" ++ later ++ "\n" ++ last ++ "\n");
    try test_pointer.spinUntilTimed(LoginText{ .h = h, .text = login_text ++ "\n" ++ later ++ "\n" ++ last }, LoginText.reached);
    try rig.keyboard().press("enter");
    try opened.wait(1);
    try testing.expectEqualStrings(long_link, opened.urls.items[0]);
    try testing.expect(h.login != null);
    _ = try rig.expectToast(notice, "studio", login_line);

    try clickButton(pointer, win.status_details);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try testing.expect(test_rig.toastOf(win, notice) == null);
    try rig.keyboard().press("ctrl+shift+alt+c");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    var clip: [256]u8 = undefined;
    try testing.expectEqualStrings(login_link, try pane_test.clipboardText(win, &clip));
    try testing.expectEqual(@as(usize, 1), opened.urls.items.len);

    _ = try rig.expectToast(notice, "studio", login_line);
    try test_rig.framesPainted(win.window);
    try clickButton(pointer, test_rig.find(win.toasts.rowOf(notice).?.root, .{ .class = "nom-toast-close" }).?);
    try rig.until(.{ .toast = .{ .win = win, .key = notice, .present = false } });
    const waiting = login_text ++ "\n" ++ later ++ "\n" ++ last ++ "\n# Still waiting.";
    try file.write("studio", waiting ++ "\n");
    try test_pointer.spinUntilTimed(LoginText{ .h = h, .text = waiting }, LoginText.reached);
    clock.ns += 10 * std.time.ns_per_s;
    win.pump();
    try testing.expect(test_rig.toastOf(win, notice) == null);
    try testing.expect(!win.palette.open);

    try clickButton(pointer, win.status_details);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try testing.expectEqual(@as(?usize, 0), win.palette.selected());
    const newer_link = "https://login.example/new";
    const newer = "# " ++ newer_link ++ "\n#2\n#3\n#4\n#5\n#6\n#7\n#8\n#9\n#10";
    try file.write("studio", waiting ++ "\n" ++ newer ++ "\n");
    try test_pointer.spinUntilTimed(LoginText{ .h = h, .text = newer }, LoginText.reached);
    try testing.expectEqual(@as(?usize, null), win.palette.selected());
    try rig.keyboard().press("enter");
    try test_rig.framesPainted(win.window);
    try testing.expect(win.palette.open);
    try testing.expectEqual(@as(usize, 1), opened.urls.items.len);
    try rig.keyboard().press("down");
    try rig.keyboard().press("enter");
    try opened.wait(2);
    try testing.expectEqualStrings(newer_link, opened.urls.items[1]);

    try clickButton(pointer, win.status_details);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try file.write("studio", waiting ++ "\n" ++ newer ++ "\npass\n");
    try rig.until(.{ .host_up = h });
    try testing.expect(h.login == null);
    try testing.expect(!win.palette.open);
    file.remove();

    try file.write("auth", login_text ++ "\n");
    const refused = try listSsh(rig, "attic", "ssh://nom-test@auth.invalid");
    var refused_listed = try Listed.init(refused);
    defer refused_listed.remove(rig);
    try waitLogin(win, &clock, refused, login_text);
    const from = test_rig.downs(refused);
    win.store.retry(refused);
    try test_pointer.spinUntilTimed(LoginText{ .h = refused, .text = null }, LoginText.reached);
    try testing.expect(test_rig.toastOf(win, .{ .host_waiting = refused.handle }) == null);
    try testing.expectEqual(from, test_rig.downs(refused));
    try waitLogin(win, &clock, refused, login_text);
    try file.write("auth", login_text ++ "\nrefuse\n");
    try rig.until(.{ .host_failed = refused });
    try testing.expectEqual(rex_host.DownReason.ssh_login_unfinished, refused.conn.down.reason);
    try testing.expect(test_rig.toastOf(win, .{ .host_waiting = refused.handle }) == null);

    const term = try rig.newSession();
    const no_link = "Welcome to Example. Authorised use only.";
    try file.write("auth", no_link ++ "\n");
    win.store.retry(refused);
    try waitLogin(win, &clock, refused, no_link);
    try clickButton(pointer, win.toasts.rowOf(.{ .host_waiting = refused.handle }).?.buttons[0]);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try testing.expect(test_rig.says(win.palette.root, no_link));
    try testing.expect(c.gtk_widget_get_mapped(win.palette.scroller) == 0);
    try rig.keyboard().press("enter");
    try rig.keyboard().press("ctrl+shift+alt+c");
    try test_rig.framesPainted(win.window);
    try testing.expect(win.palette.open);
    try testing.expectEqual(@as(usize, 2), opened.urls.items.len);
    try rig.keyboard().typeText("x");
    try rig.keyboard().press("escape");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try rig.keyboard().typeText("yz");
    try rig.until(.{ .drawn_has = .{ .term = term, .needle = "yz" } });
    var screen: [4096]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, test_rig.screenText(term, &screen), "x") == null);

    win.run(.{ .action = .palette_toggle });
    try testing.expect(c.gtk_widget_get_mapped(win.palette.entry) != 0);
    try testing.expect(c.gtk_widget_get_mapped(win.palette.heading) == 0);
    try rig.keyboard().typeText("go");
    try test_rig.framesPainted(win.window);
    try testing.expectEqualStrings("go", g.editableText(win.palette.entry));
    try rig.keyboard().press("escape");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try clickButton(pointer, win.toasts.rowOf(.{ .host_waiting = refused.handle }).?.buttons[0]);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try pointer.click(term.area);
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try testing.expect(refused.login != null);

    const asks_auth = "ask \"me@auth.invalid's password: \"\n";
    defer runtime.deleteFile(os.io(), "ssh-answers-auth") catch {};
    try file.write("auth", asks_auth);
    win.store.retry(refused);
    try test_pointer.spinUntilTimed(Asks{ .h = refused, .asks = .password }, Asks.reached);
    try pressPill(win, pointer, refused);
    try typeSecret(rig, "pq");
    try rig.keyboard().press("enter");
    try (Answers{ .label = "auth", .answers = &.{"pq"} }).expect();
    try file.write("auth", asks_auth ++ login_text ++ "\n");
    try test_pointer.spinUntilTimed(LoginText{ .h = refused, .text = login_text }, LoginText.reached);
    clock.ns += 2 * std.time.ns_per_s - 1;
    win.pump();
    try expectSigningIn(win, refused);
    clock.ns += 1;
    win.pump();
    try testing.expect(win.palette.asking == .host_login);
    try testing.expect(test_rig.says(win.palette.root, login_text));
    try testing.expect(c.gtk_widget_get_mapped(win.palette.spinner) == 0);
    try testing.expectEqual(@as(?usize, null), win.palette.selected());
    try testing.expect(test_rig.toastOf(win, .{ .host_waiting = refused.handle }) == null);
    try rig.keyboard().press("enter");
    try test_rig.framesPainted(win.window);
    try testing.expect(win.palette.open);
    try testing.expectEqual(@as(usize, 2), opened.urls.items.len);

    try file.write("auth", asks_auth ++ login_text ++ "\nask \"Verification code: \"\n");
    try test_pointer.spinUntilTimed(Asks{ .h = refused, .asks = .ssh }, Asks.reached);
    try testing.expect(win.palette.open);
    try testing.expect(win.palette.asking == .host_question);
    try testing.expect(test_rig.toastOf(win, .{ .host_waiting = refused.handle }) == null);
    try typeSecret(rig, "rs");
    try rig.keyboard().press("enter");
    try (Answers{ .label = "auth", .answers = &.{ "pq", "rs" } }).expect();
    try testing.expect(win.palette.asking == .host_login);
    try rig.keyboard().press("escape");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    _ = try rig.expectToast(.{ .host_waiting = refused.handle }, "attic", login_line);

    try clickButton(pointer, win.toasts.rowOf(.{ .host_waiting = refused.handle }).?.buttons[0]);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    win.run(.{ .action = .host_disconnect, .host = "attic" });
    try testing.expect(refused.login == null);
    try testing.expect(!win.palette.open);
    try testing.expect(c.gtk_widget_has_focus(term.area) != 0);
    try testing.expect(test_rig.toastOf(win, .{ .host_waiting = refused.handle }) == null);
    try testing.expect(try test_rig.logHas("step=started"));
    try testing.expect(!try test_rig.logHas("login.tailscale.com"));
    try testing.expect(!try test_rig.logHas("additional check"));
}

const Asks = struct {
    h: *store_mod.Host,
    asks: ?hosts.Asks,
    why: @FieldType(store_mod.Question, "why") = .first,

    fn reached(s: Asks) bool {
        const q = s.h.question orelse return s.asks == null;
        return s.asks == q.asks and s.why == q.why;
    }
};

const Answers = struct {
    label: []const u8,
    answers: []const []const u8,

    fn reached(s: Answers) bool {
        var buf: [4096]u8 = undefined;
        const kept = s.read(&buf) catch return false;
        return std.mem.count(u8, kept, "\n") >= s.answers.len;
    }

    fn read(s: Answers, buf: []u8) ![]const u8 {
        var path: [512]u8 = undefined;
        return std.Io.Dir.cwd().readFile(os.io(), try std.fmt.bufPrint(&path, "{s}/ssh-answers-{s}", .{ try env("XDG_RUNTIME_DIR"), s.label }), buf);
    }

    fn expect(s: Answers) !void {
        try test_pointer.spinUntilTimed(s, reached);
        var buf: [4096]u8 = undefined;
        var kept = std.mem.tokenizeScalar(u8, try s.read(&buf), '\n');
        for (s.answers) |answer| {
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(answer, &digest, .{});
            try testing.expectEqualStrings(&std.fmt.bytesToHex(digest, .lower), kept.next().?);
        }
        try testing.expectEqual(@as(?[]const u8, null), kept.next());
    }
};

fn filesHolding(needle: []const u8) !usize {
    var n: usize = 0;
    for ([_][:0]const u8{ "XDG_RUNTIME_DIR", "HOME", "XDG_CONFIG_HOME", "XDG_STATE_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME" }) |name| {
        var dir = std.Io.Dir.cwd().openDir(os.io(), try env(name), .{ .iterate = true }) catch continue;
        defer dir.close(os.io());
        var walker = try dir.walk(testing.allocator);
        defer walker.deinit();
        while (walker.next(os.io()) catch null) |entry| {
            if (entry.kind != .file) continue;
            const text = entry.dir.readFileAlloc(os.io(), entry.basename, testing.allocator, .limited(1 << 28)) catch continue;
            defer testing.allocator.free(text);
            n += @intFromBool(std.mem.indexOf(u8, text, needle) != null);
        }
    }
    return n;
}

fn procRead(a: std.mem.Allocator, comptime path: []const u8, args: anytype) ![]const u8 {
    var path_buf: [96]u8 = undefined;
    const fd = try os.open(try std.fmt.bufPrint(&path_buf, "/proc/" ++ path, args), .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    defer os.close(fd);
    var text: std.ArrayList(u8) = .empty;
    var part: [4096]u8 = undefined;
    while (true) {
        const n = try os.read(fd, &part);
        if (n == 0) return text.items;
        try text.appendSlice(a, part[0..n]);
    }
}

fn childrenHolding(a: std.mem.Allocator, pid: std.os.linux.pid_t, comptime file: []const u8, needle: []const u8) !usize {
    var n: usize = 0;
    var path: [64]u8 = undefined;
    var threads = try std.Io.Dir.cwd().openDir(os.io(), try std.fmt.bufPrint(&path, "/proc/{d}/task", .{pid}), .{ .iterate = true });
    defer threads.close(os.io());
    var each_thread = threads.iterate();
    while (try each_thread.next(os.io())) |thread| {
        var each = std.mem.tokenizeScalar(u8, procRead(a, "{d}/task/{s}/children", .{ pid, thread.name }) catch continue, ' ');
        while (each.next()) |word| {
            const child = try std.fmt.parseInt(std.os.linux.pid_t, word, 10);
            n += @intFromBool(std.mem.indexOf(u8, procRead(a, "{d}/" ++ file, .{child}) catch continue, needle) != null);
            n += childrenHolding(a, child, file, needle) catch continue;
        }
    }
    return n;
}

fn expectAsking(win: *Window, h: *store_mod.Host, pill: [:0]const u8) !void {
    win.refresh();
    const cells = win.sidebar.cells.get(rows.hostKey(h)).?;
    try testing.expect(c.gtk_widget_get_visible(cells.pill.?) != 0);
    try testing.expectEqualStrings(pill, std.mem.span(c.gtk_button_get_label(@ptrCast(cells.pill.?)).?));
    try testing.expect(c.gtk_widget_get_visible(cells.dot) != 0);
    try testing.expect(c.gtk_widget_has_css_class(cells.dot, "nom-row-dot-asking") != 0);
    try testing.expect(c.gtk_widget_get_visible(cells.lead.?.spinner.?) == 0);
    try testing.expectEqualStrings("nom-prompt-globe-symbolic", std.mem.span(c.gtk_image_get_icon_name(@ptrCast(cells.lead.?.icon)).?));
}

fn randomWord(buf: []u8) []u8 {
    const io_random = std.Random.IoSource{ .io = os.io() };
    for (buf) |*ch| ch.* = 'a' + io_random.interface().uintLessThan(u8, 26);
    return buf;
}

fn typeSecret(rig: *Rig, word: []const u8) !void {
    for (word) |ch| switch (ch) {
        '"' => try rig.keyboard().press("shift+'"),
        '\\' => try rig.keyboard().press("\\"),
        else => try rig.keyboard().typeText(&.{ch}),
    };
    try test_pointer.spinUntilTimed(FieldHolds{ .win = rig.win.?, .n = word.len }, FieldHolds.reached);
}

fn expectSigningIn(win: *Window, h: *store_mod.Host) !void {
    try test_pointer.spinUntil(SigningIn{ .win = win, .h = h }, SigningIn.reached);
    try testing.expect(test_rig.says(win.palette.root, "Signing in\u{2026}"));
    try testing.expect(c.gtk_widget_get_mapped(win.palette.spinner) != 0);
    try testing.expect(!test_rig.says(win.palette.root, "Return"));
    try testing.expectEqualStrings("", g.editableText(win.palette.entry));
    try testing.expect(c.gtk_editable_get_editable(@ptrCast(win.palette.entry)) == 0);
    try testing.expectEqual(@as(?usize, null), win.palette.selected());
    try testing.expect(holdsKeyboard(win, win.palette.root));
    try testing.expect(test_rig.toastOf(win, .{ .host_waiting = h.handle }) == null);
}

const SigningIn = struct {
    win: *Window,
    h: *store_mod.Host,

    fn reached(s: SigningIn) bool {
        return s.win.palette.open and switch (s.win.palette.asking) {
            .host_question => |asked| asked.host == s.h.handle and asked.serial == null,
            else => false,
        };
    }
};

fn expectAskedInBox(win: *Window, h: *store_mod.Host, note: []const u8) !void {
    try testing.expect(win.palette.open);
    try testing.expectEqual(h.handle, win.palette.asking.host_question.host);
    try testing.expectEqual(h.question.?.serial, win.palette.asking.host_question.serial.?);
    try testing.expect(test_rig.says(win.palette.root, note));
    try testing.expect(c.gtk_widget_get_mapped(win.palette.spinner) == 0);
    try testing.expectEqualStrings("", g.editableText(win.palette.entry));
    try testing.expect(holdsKeyboard(win, win.palette.root));
    try testing.expect(test_rig.toastOf(win, .{ .host_waiting = h.handle }) == null);
}

const FieldHolds = struct {
    win: *Window,
    n: usize,

    fn reached(s: FieldHolds) bool {
        return g.editableText(s.win.palette.entry).len == s.n;
    }
};

test "a question from ssh: no box opens by itself; the notice, the host's page and its row say what is wanted; the pill, the page's button and the notice's Answer open the box, whose field is masked; nothing typed isn't sent and too long an answer says so; Escape or a click in a pane empties the field and leaves the question, whose notice comes back; an answer reaches ssh whole, and its box stays, signing in, where no key or click does anything and the field is empty; a wrong one asks again in that box, in a box left before then only in a notice; Cancel ends the login and its helper while it asks, signs in and waits for its next try, and waits for a Retry; a host key asked for after a password is trusted only by picking its row, and the box closes once the host is up, a held key typing nothing; a refusal after an answer closes it to the toast; two hosts' questions don't mix; a program's prompt, an agent's list and a server action's list or close question never cover the box, and an agent's split leaves it the keyboard; a refusal after an answer, ssh giving up with the box untouched or half typed, a Retry, a disconnect, also once answered, and a removed host each close it, and what is typed next reaches the focused pane; the secret is in no file, log, report, argv or environment, where a planted word is found; a press on a question older than 90 s asks afresh and its box opens at the new question, but not once the person has done something else or that attempt has failed; after a late answer ssh can't connect after, the box says the login timed out, and after a drop soon after an answer that the connection dropped" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    var asleep: test_store.FakeNs = .{ .ns = 1000 * std.time.ns_per_s };
    rig.store.asleep_clock = .{ .ctx = &asleep, .func = test_store.FakeNs.read };
    defer rig.store.asleep_clock = .asleep;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try rig.until(.{ .hosts_read = rig.host() });
    const session = (try rig.newSession()).pane.session;
    var watch: keys_test.Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    const held_key = test_keyboard.code("m") + 8;
    const runtime = try std.Io.Dir.cwd().openDir(os.io(), try env("XDG_RUNTIME_DIR"), .{});
    defer runtime.close(os.io());
    defer runtime.deleteFile(os.io(), "studio") catch {};
    defer for ([_][]const u8{ "ssh-answers-studio", "ssh-answers-auth", "planted" }) |name| runtime.deleteFile(os.io(), name) catch {};
    const asks_password = "ask \"me@studio.invalid's password: \"\n";
    const asks_code = "ask \"(me@studio.invalid) Verification code: \"\n";
    var wrong_buf: [9]u8 = undefined;
    const wrong = randomWord(&wrong_buf);
    var secret_buf: [14]u8 = undefined;
    const secret = randomWord(&secret_buf);
    secret[4] = '"';
    secret[8] = '\\';
    var file: LoginFile = .{};
    defer file.remove();
    const h = try listSsh(rig, "studio", "ssh://me@studio.invalid");
    var h_listed = try Listed.init(h);
    defer h_listed.remove(rig);
    const notice: @import("../desk/toasts.zig").Key = .{ .host_waiting = h.handle };

    try rig.until(.{ .host_down = h });
    win.place.leave();
    win.place.saved_host = h.key;
    win.refresh();
    try expectPage(win, "Connecting to studio", "Couldn\u{2019}t reach the host. Check that it\u{2019}s turned on and connected to the same network.");
    win.place.saved_host = null;
    try file.write("studio", asks_password);
    try runtime.symLink(os.io(), "rex2", "studio", .{});

    try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .password }, Asks.reached);
    const shown = try rig.expectToast(notice, "studio", "Waiting for a password");
    try testing.expectEqualStrings("Answer", shown.buttons[0].?.label);
    try testing.expect(!win.palette.open);
    try expectAsking(win, h, "Sign In\u{2026}");
    const pill = win.sidebar.cells.get(rows.hostKey(h)).?.pill.?;
    try test_rig.framesPainted(win.window);
    const dot = try test_rig.Pixels.read(win.sidebar.cells.get(rows.hostKey(h)).?.dot);
    defer dot.deinit();
    const warning = win.chrome().chromePalette().warning;
    try testing.expectEqual(warning, dot.at(dot.width / 2, dot.height / 2));
    try testing.expectEqual(warning, @import("toast_display_test.zig").colourOf(pill));
    win.place.leave();
    win.place.saved_host = h.key;
    win.refresh();
    try expectPage(win, "studio Needs Your Answer", "Enter the password for me@studio.invalid.");
    try testing.expectEqualStrings(hosts.key_icon, std.mem.span(c.adw_status_page_get_icon_name(@ptrCast(win.status)).?));
    try testing.expectEqualStrings("Finish Setup\u{2026}", std.mem.span(c.gtk_button_get_label(@ptrCast(win.status_details)).?));
    try rig.apply(popover_test.above);
    try testing.expect(c.gtk_widget_has_css_class(win.bar.dot, "nom-row-dot-asking") != 0);
    try pointer.click(win.bar.lead.cell);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try expectAskedInBox(win, h, "Sign in to studio as me.");
    win.palette.close();
    try rig.apply("");
    _ = try rig.expectToast(notice, "studio", "Waiting for a password");
    try clickButton(pointer, test_rig.find(win.toasts.rowOf(notice).?.root, .{ .class = "nom-toast-close" }).?);
    try rig.until(.{ .toast = .{ .win = win, .key = notice, .present = false } });

    try clickButton(pointer, pill);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    for ([_][]const u8{ "studio", "Sign in to studio as me.", "Sign In", "Return", "Cancel", "Ctrl+Shift+." }) |text| {
        errdefer std.debug.print("the box lacks {s}\n", .{text});
        try testing.expect(test_rig.says(win.palette.root, text));
    }
    try testing.expect(c.gtk_entry_get_visibility(@ptrCast(win.palette.entry)) == 0);
    try testing.expectEqualStrings("Password", std.mem.span(c.gtk_entry_get_placeholder_text(@ptrCast(win.palette.entry)).?));
    try rig.keyboard().press("enter");
    try test_rig.framesPainted(win.window);
    try testing.expect(win.palette.open);
    const long: [1001:0]u8 = @splat('x');
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), &long);
    try testing.expect(test_rig.says(win.palette.root, "That answer is too long."));
    try testing.expect(!test_rig.says(win.palette.root, "Return"));
    try rig.keyboard().press("enter");
    try test_rig.framesPainted(win.window);
    try testing.expect(win.palette.open);
    try rig.keyboard().press("escape");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try testing.expectEqualStrings("", g.editableText(win.palette.entry));
    try testing.expect(c.gtk_entry_get_visibility(@ptrCast(win.palette.entry)) != 0);
    try testing.expect(h.question != null);

    try clickButton(pointer, win.status_details);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try testing.expectEqualStrings("", g.editableText(win.palette.entry));
    try typeSecret(rig, wrong);
    try test_rig.framesPainted(win.window);
    const asking_height = c.gtk_widget_get_height(win.palette.root);
    try rig.keyboard().press("enter");
    try expectSigningIn(win, h);
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(asking_height, c.gtk_widget_get_height(win.palette.root));
    try (Answers{ .label = "studio", .answers = &.{wrong} }).expect();
    try expectDialling(win, h);
    try testing.expect(c.gtk_widget_get_visible(pill) == 0);
    try expectPage(win, "Connecting to studio", "");
    try rig.keyboard().typeText("xy");
    try rig.keyboard().press("down");
    try rig.keyboard().press("enter");
    try pointer.moveOnto(@ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), 0).?));
    try test_rig.quickClicks(pointer, 2);
    try rig.keyboard().hold("m");
    errdefer rig.keyboard().lift("m") catch {};
    try watch.hear(held_key, 3);
    try expectSigningIn(win, h);

    try file.write("studio", asks_password ++ asks_password);
    try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .password, .why = .wrong_answer }, Asks.reached);
    try watch.hear(held_key, 3);
    try rig.keyboard().lift("m");
    try expectAskedInBox(win, h, "Sign in to studio as me.\nThat password didn\u{2019}t work.");
    win.refresh();
    try expectPage(win, "studio Needs Your Answer", "That password didn\u{2019}t work.\n\nEnter the password for me@studio.invalid.");
    try typeSecret(rig, secret);
    try test_rig.framesPainted(win.window);
    const asking_again_height = c.gtk_widget_get_height(win.palette.root);
    try pointer.moveOnto(@ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), 0).?));
    try test_rig.quickClicks(pointer, 2);
    try expectSigningIn(win, h);
    try testing.expect(test_rig.says(win.palette.root, "Sign in to studio as me.\n"));
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(asking_again_height, c.gtk_widget_get_height(win.palette.root));
    try (Answers{ .label = "studio", .answers = &.{ wrong, secret } }).expect();
    try rig.keyboard().press("escape");
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try testing.expect(test_rig.toastOf(win, notice) == null);

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var escaped_buf: [32]u8 = undefined;
    var escaped: std.Io.Writer = .fixed(&escaped_buf);
    try std.json.Stringify.value(@as([]const u8, secret), .{}, &escaped);
    const in_json = std.mem.trim(u8, escaped.buffered(), "\"");
    var planted_buf: [14]u8 = undefined;
    const planted = randomWord(&planted_buf);
    var planted_path: [512]u8 = undefined;
    try test_rig.writeFile(try std.fmt.bufPrint(&planted_path, "{s}/planted", .{try env("XDG_RUNTIME_DIR")}), planted);
    const in_file = try filesHolding(planted);
    try testing.expect(in_file > 0);
    @import("../log.zig").kept(.main, "planted", "{s}", .{planted});
    try testing.expect(try test_rig.logHas(planted));
    try testing.expect(try filesHolding(planted) > in_file);
    try testing.expect(try childrenHolding(arena.allocator(), std.os.linux.getpid(), "cmdline", "ssh-tunnel") > 0);
    try testing.expect(try childrenHolding(arena.allocator(), std.os.linux.getpid(), "environ", "SSH_ASKPASS=") > 0);
    win.run(.{ .action = .debug_copy });
    var report_buf: [8192]u8 = undefined;
    const report = try pane_test.clipboardText(win, &report_buf);
    try testing.expect(report.len < report_buf.len);
    try testing.expect(std.mem.indexOf(u8, report, "studio") != null);
    for ([_][]const u8{ secret, in_json, wrong }, 0..) |word, i| {
        errdefer std.debug.print("word {d} leaked\n", .{i});
        try testing.expectEqual(@as(usize, 0), try filesHolding(word));
        try testing.expectEqual(@as(usize, 0), try childrenHolding(arena.allocator(), std.os.linux.getpid(), "cmdline", word));
        try testing.expectEqual(@as(usize, 0), try childrenHolding(arena.allocator(), std.os.linux.getpid(), "environ", word));
        try testing.expect(std.mem.indexOf(u8, report, word) == null);
    }

    try rig.showDrawn(rig.host(), session);
    const term = rig.findPane(session, null, false).?;
    try file.write("studio", asks_password ++ asks_password ++ asks_code);
    try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .server }, Asks.reached);
    _ = try rig.expectToast(notice, "studio", "Waiting for an answer");
    try testing.expect(!win.palette.open);
    try rig.keyboard().typeText("yz");
    try rig.until(.{ .drawn_has = .{ .term = term, .needle = "yz" } });
    try clickButton(pointer, pill);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try expectAskedInBox(win, h, "Sign in to studio as me.\n\nstudio asks:\n(me@studio.invalid) Verification code:");
    try pointer.click(term.area);
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try testing.expect(h.question != null);
    _ = try rig.expectToast(notice, "studio", "Waiting for an answer");
    try pressPill(win, pointer, h);
    try typeSecret(rig, wrong);
    try rig.keyboard().press("enter");
    try expectSigningIn(win, h);
    try pointer.click(term.area);
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try file.write("studio", asks_password ++ asks_password ++ asks_code ++ asks_code);
    try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .server, .why = .wrong_answer }, Asks.reached);
    _ = try rig.expectToast(notice, "studio", "That answer didn\u{2019}t work.");
    try testing.expect(!win.palette.open);
    for ([_]enum { asking, signing_in, between_tries }{ .asking, .signing_in, .between_tries }) |part| {
        errdefer std.debug.print("canceled while {t}\n", .{part});
        if (part != .asking) {
            try file.write("studio", if (part == .signing_in) asks_password else asks_password ++ "close\n");
            win.store.retry(h);
            try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .password }, Asks.reached);
        }
        try pressPill(win, pointer, h);
        if (part != .asking) {
            try typeSecret(rig, wrong);
            try rig.keyboard().press("enter");
            try (Answers{ .label = "studio", .answers = if (part == .signing_in) &.{ wrong, secret, wrong, wrong } else &.{ wrong, secret, wrong, wrong, wrong } }).expect();
            if (part == .between_tries) try rig.until(.{ .host_down = h });
            try expectSigningIn(win, h);
        }
        if (part == .signing_in) try pointer.click(@ptrCast(c.gtk_list_box_get_row_at_index(@ptrCast(win.palette.list), 1).?)) else try rig.keyboard().press("ctrl+shift+.");
        try rig.until(.{ .palette = .{ .win = win, .open = false } });
        try test_pointer.spinUntil(win, paneHoldsKeyboard);
        try rig.until(.{ .host_failed = h });
        try testing.expectEqual(rex_host.DownReason.ssh_cancelled, h.conn.down.reason);
        try testing.expectEqual(@as(usize, 0), try childrenHolding(arena.allocator(), std.os.linux.getpid(), "cmdline", "ssh-tunnel"));
        try testing.expect(test_rig.toastOf(win, .{ .host_unreachable = h.handle }) == null);
        try testing.expect(test_rig.toastOf(win, notice) == null);
    }
    try expectFailed(win, h);
    try testing.expectEqualStrings("Retry", std.mem.span(c.gtk_button_get_label(@ptrCast(pill)).?));
    const body = try openTrouble(win, pointer, h);
    try testing.expect(test_rig.says(body, "You canceled a question from ssh, so nom stopped connecting. Retry to answer ssh\u{2019}s questions again."));
    win.popovers.close(.ask);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });

    try file.write("studio", asks_password);
    try clickButton(pointer, pill);
    try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .password }, Asks.reached);
    try clickButton(pointer, pill);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try typeSecret(rig, wrong);
    try rig.keyboard().press("enter");
    try expectSigningIn(win, h);
    try file.write("studio", asks_password ++ asks_trust);
    try test_pointer.spinUntilTimed(Asks{ .h = h, .asks = .host_key }, Asks.reached);
    try expectAsking(win, h, "Answer\u{2026}");
    try testing.expect(win.palette.open);
    try testing.expect(test_rig.toastOf(win, notice) == null);
    try testing.expect(test_rig.says(win.palette.root, "This Host Is Waiting"));
    try testing.expect(c.gtk_widget_get_mapped(win.palette.entry) == 0);
    try testing.expectEqual(@as(?usize, null), win.palette.selected());
    try rig.keyboard().press("enter");
    try rig.keyboard().press("ctrl+shift+alt+c");
    try test_rig.framesPainted(win.window);
    try testing.expect(win.palette.open);
    try testing.expect(h.question != null);
    try rig.keyboard().press("down");
    try rig.keyboard().press("enter");
    try expectSigningIn(win, h);
    try testing.expect(c.gtk_widget_get_mapped(win.palette.entry) == 0);
    try (Answers{ .label = "studio", .answers = &.{ wrong, secret, wrong, wrong, wrong, wrong, "yes" } }).expect();
    rig.host().typed = null;
    const from = rig.store.now();
    try rig.keyboard().hold("m");
    try watch.hear(held_key, 3);
    try file.write("studio", asks_password ++ asks_trust ++ "pass\n");
    try rig.until(.{ .host_up = h });
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try test_pointer.spinUntil(win, paneHoldsKeyboard);
    try watch.hear(held_key, 3);
    try testing.expectEqual(@as(usize, 0), rig.sent("client.key", from));
    try testing.expect(rig.host().typed == null);
    try rig.keyboard().lift("m");
    try testing.expect(c.gtk_widget_get_visible(pill) == 0);

    var other: LoginFile = .{};
    try other.write("auth", asks_code);
    defer other.remove();
    const attic = try listSsh(rig, "attic", "ssh://me@auth.invalid");
    var attic_listed = try Listed.init(attic);
    defer attic_listed.remove(rig);
    try test_pointer.spinUntilTimed(Asks{ .h = attic, .asks = .server }, Asks.reached);
    try clickButton(pointer, win.toasts.rowOf(.{ .host_waiting = attic.handle }).?.buttons[0]);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try typeSecret(rig, wrong);
    try rig.keyboard().press("enter");
    try expectSigningIn(win, attic);
    try other.write("auth", asks_code ++ "refuse\n");
    try rig.until(.{ .host_failed = attic });
    try testing.expectEqual(rex_host.DownReason.ssh_answer_refused, attic.conn.down.reason);
    _ = try rig.expectToast(.{ .host_unreachable = attic.handle }, "Couldn\u{2019}t connect to attic", "ssh couldn\u{2019}t log in to attic. Retry to try again.");
    try testing.expect(!win.palette.open);
    try rig.keyboard().typeText("aa");
    try rig.until(.{ .drawn_has = .{ .term = term, .needle = "yzaa" } });
    const client = try Rig.openClient(try env("NOM_GUI_TEST_REX"));
    defer client.close();
    const me = rig.host().client_id.?;
    for ([_][]const u8{ "yzaabb", "yzaabbcc", "yzaabbccdd", "yzaabbccddee", "yzaabbccddeeff", "yzaabbccddeeffgg" }, [_]enum { ssh_quits_untouched, ssh_quits, retried, disconnected, disconnected_signing_in, removed }{ .ssh_quits_untouched, .ssh_quits, .retried, .disconnected, .disconnected_signing_in, .removed }) |line, ends| {
        errdefer std.debug.print("the question ended by {t}\n", .{ends});
        try other.write("auth", asks_code);
        if (attic.conn == .paused) win.run(.{ .action = .host_connect, .host = "attic" }) else win.store.retry(attic);
        try test_pointer.spinUntilTimed(Asks{ .h = attic, .asks = .server }, Asks.reached);
        try clickButton(pointer, win.toasts.rowOf(.{ .host_waiting = attic.handle }).?.buttons[0]);
        try rig.until(.{ .palette = .{ .win = win, .open = true } });
        const secret_typed = if (ends == .ssh_quits_untouched) "" else "mn";
        try typeSecret(rig, secret_typed);
        const signing_in = ends == .disconnected_signing_in;
        if (signing_in) {
            try rig.keyboard().press("enter");
            try expectSigningIn(win, attic);
            try rig.keyboard().typeText("kl");
        }
        try pointer.click(win.sidebar.cells.get(popover_test.tabKey(rig.host().view(session).?.windowList()[0].window_id.?)).?.row);
        const covered_at = rig.store.now();
        try rig.raisePrompt();
        try testing.expect(win.prompt == null);
        try testing.expectEqual(@as(usize, 1), test_rig.records(rig.host(), .call, "client.reply", covered_at));
        try testing.expectError(error.TestCallFailed, client.call("client.perform", .{ .client_id = me, .action = "session.switch" }));
        if (ends == .ssh_quits) {
            win.queued(rig.host(), "{\"client_actions\":[{\"action\":\"session.switch\"},{\"action\":\"client.tab.unread\"},{\"action\":\"client.tab.close\"}]}");
            try test_pointer.spinUntil(win, test_rig.scriptsRan);
            try testing.expect(win.palette.asking == .host_question);
            try testing.expect(win.attention.unreadTab(rig.host(), &rig.host().view(session).?.windowList()[0]));
            try testing.expect(c.gtk_widget_get_visible(win.popovers.ask) == 0);
        }
        if (ends == .removed) {
            try client.call("client.perform", .{ .client_id = me, .action = "pane.split.right" });
            _ = try rig.tabAppears(try test_rig.Block.of(rig, term), &.{});
        }
        try testing.expect(holdsKeyboard(win, win.palette.root));
        try testing.expectEqualStrings(if (signing_in) "" else secret_typed, g.editableText(win.palette.entry));
        switch (ends) {
            .ssh_quits_untouched, .ssh_quits => try other.write("auth", asks_code ++ "quit\n"),
            .retried => win.store.retry(attic),
            .disconnected, .disconnected_signing_in => try client.call("client.perform", .{ .client_id = me, .action = "client.host.disconnect", .args = .{ .host = "attic" } }),
            .removed => try client.call("hosts.remove", .{ .id = attic_listed.id }),
        }
        try rig.until(.{ .palette = .{ .win = win, .open = false } });
        if (ends == .ssh_quits_untouched or ends == .ssh_quits) {
            try rig.until(.{ .host_failed = attic });
            _ = try rig.expectToast(.{ .host_unreachable = attic.handle }, "Couldn\u{2019}t connect to attic", "The login to attic didn\u{2019}t finish. Retry to start it again.");
        }
        const focused = rig.findPane(session, win.tabs.focused, false).?;
        try rig.keyboard().typeText(line[line.len - 2 ..]);
        try rig.until(.{ .drawn_has = .{ .term = focused, .needle = if (ends == .removed) line[line.len - 2 ..] else line } });
        if (attic.conn == .paused) {
            try testing.expect(attic.question == null);
            try testing.expect(test_rig.toastOf(win, .{ .host_waiting = attic.handle }) == null);
        }
        if (ends == .removed) try pointer.click(term.area);
    }

    const asks_den = "ask \"me@den.invalid's password: \"\n";
    var den_file: LoginFile = .{};
    try den_file.write("den", asks_den);
    defer den_file.remove();
    defer runtime.deleteFile(os.io(), "ssh-answers-den") catch {};
    const den = try listSsh(rig, "den", "ssh://me@den.invalid");
    var den_listed = try Listed.init(den);
    defer den_listed.remove(rig);
    const den_notice: @import("../desk/toasts.zig").Key = .{ .host_waiting = den.handle };
    try test_pointer.spinUntilTimed(Asks{ .h = den, .asks = .password }, Asks.reached);
    for ([_]enum { waited, from_box, clicked, typed, notified, covered, failed }{ .waited, .from_box, .clicked, .typed, .notified, .covered, .failed }) |meanwhile| {
        errdefer std.debug.print("a press on a stale question, then {t}\n", .{meanwhile});
        _ = try rig.expectToast(den_notice, "den", "Waiting for a password");
        const stale_serial = den.question.?.serial;
        try den_file.write("den", if (meanwhile == .failed) "refuse\n" else "");
        asleep.ns += hosts.question_stale_after_ns;
        if (meanwhile == .from_box) win.run(.{ .action = .tab_rename });
        try clickButton(pointer, win.toasts.rowOf(den_notice).?.buttons[0]);
        try test_pointer.spinUntil(PressTaken{ .win = win, .h = den }, PressTaken.reached);
        try testing.expect(!win.palette.open);
        switch (meanwhile) {
            .waited, .from_box => {},
            .clicked => try pointer.click(term.area),
            .typed => try rig.keyboard().typeText("a"),
            .notified => {
                var target: [320]u8 = undefined;
                c.g_action_group_activate_action(@ptrCast(rig.app.?), "focus-block", c.g_variant_new_string(notify.target(&target, rig.host(), (try test_rig.Block.of(rig, term)).block).?));
            },
            .covered => try rig.raisePrompt(),
            .failed => {
                try rig.until(.{ .host_failed = den });
                win.store.retry(den);
            },
        }
        try den_file.write("den", asks_den);
        try test_pointer.spinUntilTimed(AsksAnew{ .h = den, .after = stale_serial }, AsksAnew.reached);
        try test_rig.framesPainted(win.window);
        const opens = meanwhile == .waited or meanwhile == .from_box;
        try testing.expectEqual(opens, win.palette.open and win.palette.asking == .host_question);
        if (opens) {
            try testing.expect(test_rig.says(win.palette.root, "Sign in to den as me."));
            try testing.expect(holdsKeyboard(win, win.palette.root));
            win.palette.close();
        }
        if (meanwhile == .covered) {
            try testing.expect(win.prompt != null);
            try rig.keyboard().press("escape");
            try rig.until(.{ .palette = .{ .win = win, .open = false } });
        }
    }

    for ([_]struct { waited_ns: u64, why: @FieldType(store_mod.Question, "why"), notice: []const u8 }{
        .{ .waited_ns = hosts.question_stale_after_ns, .why = .timed_out, .notice = "The login timed out. Enter the password again." },
        .{ .waited_ns = 0, .why = .dropped, .notice = "The connection dropped. Enter the password again." },
    }) |late| {
        errdefer std.debug.print("answered {d} ns after it was asked\n", .{late.waited_ns});
        const answered_serial = den.question.?.serial;
        try clickButton(pointer, win.toasts.rowOf(den_notice).?.buttons[0]);
        try rig.until(.{ .palette = .{ .win = win, .open = true } });
        try den_file.write("den", asks_den ++ "close\n");
        asleep.ns += late.waited_ns;
        try typeSecret(rig, wrong);
        try rig.keyboard().press("enter");
        try test_pointer.spinUntilTimed(AsksAnew{ .h = den, .after = answered_serial }, AsksAnew.reached);
        try testing.expectEqual(late.why, den.question.?.why);
        try expectAskedInBox(win, den, try std.mem.concat(arena.allocator(), u8, &.{ "Sign in to den as me.\n", late.notice }));
        try rig.keyboard().press("escape");
        try rig.until(.{ .palette = .{ .win = win, .open = false } });
        _ = try rig.expectToast(den_notice, "den", late.notice);
    }

    const asks_nook = "ask \"me@nook.invalid's password: \"\n";
    var nook_file: LoginFile = .{};
    try nook_file.write("nook", "");
    defer nook_file.remove();
    defer runtime.deleteFile(os.io(), "ssh-answers-nook") catch {};
    const nook = try listSsh(rig, "nook", "ssh://me@nook.invalid");
    const nook_id = try testing.allocator.dupe(u8, nook.listed_id);
    defer testing.allocator.free(nook_id);
    const nook_notice: @import("../desk/toasts.zig").Key = .{ .host_waiting = nook.handle };
    try clickButton(pointer, win.toasts.rowOf(den_notice).?.buttons[0]);
    try rig.until(.{ .palette = .{ .win = win, .open = true } });
    try typeSecret(rig, wrong);
    try rig.keyboard().press("enter");
    try nook_file.write("nook", asks_nook);
    try test_pointer.spinUntilTimed(Asks{ .h = nook, .asks = .password }, Asks.reached);
    _ = try rig.expectToast(nook_notice, "nook", "Waiting for a password");
    try expectSigningIn(win, den);
    try clickButton(pointer, win.toasts.rowOf(nook_notice).?.buttons[0]);
    try test_pointer.spinUntil(ShowsHost{ .win = win, .h = nook }, ShowsHost.reached);
    try den_file.write("den", asks_den ++ "refuse\n");
    try rig.until(.{ .toast = .{ .win = win, .key = .{ .host_unreachable = den.handle } } });
    try expectAskedInBox(win, nook, "Sign in to nook as me.");
    try typeSecret(rig, wrong);
    try rig.keyboard().press("enter");
    try expectSigningIn(win, nook);
    try (Answers{ .label = "nook", .answers = &.{wrong} }).expect();
    try client.call("hosts.remove", .{ .id = nook_id });
    try rig.until(.{ .palette = .{ .win = win, .open = false } });
    try testing.expect(paneHoldsKeyboard(win));
}

const asks_trust = "ask \"The authenticity of host 'studio.invalid (192.0.2.7)' can't be established.\\nED25519 key fingerprint is: SHA256:AAAAexampleexampleexampleexampleexampleexam\\nThis key is not known by any other names.\\nAre you sure you want to continue connecting (yes/no/[fingerprint])? \"\n";

const Meaning = std.meta.Tag(@import("palette.zig").Asking);

const Opener = struct {
    means: Meaning,
    finds: []const u8 = "",
    by: union(enum) { action: @import("../desk/actions.zig").Action, recorder, forward_row, program, setting, spinner: *store_mod.Host, pill: *store_mod.Host },

    fn ready(self: Opener, rig: *Rig, session: api.SessionId) !void {
        const win = rig.win.?;
        try rig.showDrawn(rig.host(), session);
        if (self.means == .move_to_tab) {
            const tabs = rig.host().view(session).?.windowList().len;
            win.run(.{ .action = .tab_new });
            try test_pointer.spinUntil(transfer_test.Windows{ .h = rig.host(), .s = session, .want = tabs + 1 }, transfer_test.Windows.reached);
        }
        if (self.by == .forward_row) {
            win.run(.{ .action = .forward_port });
            test_rig.enterText(win, "9");
            try rig.until(.{ .listening = win });
            try test_pointer.spinUntilTimed(win, hasForwardRow);
        }
    }

    fn open(self: Opener, rig: *Rig, pointer: test_pointer.Pointer) !void {
        const win = rig.win.?;
        switch (self.by) {
            .action => |action| win.run(.{ .action = action }),
            .recorder => {
                win.run(.{ .action = .shortcuts_edit });
                try rig.keyboard().press("enter");
                try rig.until(.{ .palette = .{ .win = win, .open = true, .record = true } });
            },
            .forward_row => {
                try pointer.click(win.sidebar.cells.get(try forwardRow(win)).?.row);
                try test_pointer.spinUntil(win, showsRows);
            },
            .program => try rig.raisePrompt(),
            .setting => {
                win.run(.{ .action = .palette_toggle });
                test_rig.enterText(win, "notification rate limit");
            },
            .spinner => |h| {
                win.refresh();
                try pointer.click(win.sidebar.cells.get(rows.hostKey(h)).?.lead.?.cell);
                try test_pointer.spinUntil(ShowsHost{ .win = win, .h = h }, ShowsHost.reached);
            },
            .pill => |h| try pressPill(win, pointer, h),
        }
    }
};

fn forwardRow(win: *Window) !rows.Key {
    win.refresh();
    for (win.listed.rows) |row| if (row.key.kind == .forward) return row.key;
    return error.TestNoForwardRow;
}

fn pressPill(win: *Window, pointer: test_pointer.Pointer, h: *store_mod.Host) !void {
    win.refresh();
    try clickButton(pointer, win.sidebar.cells.get(rows.hostKey(h)).?.pill.?);
    try test_pointer.spinUntil(ShowsHost{ .win = win, .h = h }, ShowsHost.reached);
}

const ShowsHost = struct {
    win: *Window,
    h: *store_mod.Host,

    fn reached(s: ShowsHost) bool {
        return switch (s.win.palette.asking) {
            .host_question => |asked| asked.host == s.h.handle,
            .host_login => |handle| handle == s.h.handle,
            else => false,
        };
    }
};

const PressTaken = struct {
    win: *Window,
    h: *store_mod.Host,

    fn reached(s: PressTaken) bool {
        return s.h.question == null or s.win.palette.open and s.win.palette.asking == .host_question;
    }
};

const AsksAnew = struct {
    h: *store_mod.Host,
    after: u32,

    fn reached(s: AsksAnew) bool {
        const q = s.h.question orelse return false;
        return q.serial != s.after;
    }
};

const RowsAndForwards = struct {
    sessions: usize,
    hosts: usize,
    forwards: usize,

    fn of(rig: *Rig) RowsAndForwards {
        return .{ .sessions = rig.host().sessions.items.len, .hosts = rig.store.hosts.items.len, .forwards = rig.win.?.fwd.children.items.len };
    }
};

test "every box and a question from ssh, each opened over the other: Return answers the one on screen; no box's Return reaches ssh, and a question's Return does nothing another box asks; a key held in the box when it closes, signed in or ended by itself, types in no pane; a program's prompt over any box, a menu, Insert Path or Edit Host is refused and takes no keyboard, and one under a box the person opens is answered at once; Edit Host keeps the keyboard while another client splits the pane, and the new pane gets it when it closes" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    var opened: test_rig.Opened = .{};
    opened.installLinks(win);
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try rig.until(.{ .hosts_read = rig.host() });
    const session = (try rig.newSession()).pane.session;
    c.gtk_window_set_default_size(@ptrCast(win.window), 1240, 900);
    try test_pointer.spinUntil(win, wideEnough);
    const runtime = try std.Io.Dir.cwd().openDir(os.io(), try env("XDG_RUNTIME_DIR"), .{});
    defer runtime.close(os.io());
    defer for ([_][]const u8{ "ssh-answers-key", "ssh-answers-word", "ssh-answers-other" }) |name| runtime.deleteFile(os.io(), name) catch {};
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var files: [4]LoginFile = @splat(.{});
    try files[0].write("key", try std.mem.concat(arena.allocator(), u8, &@as([30][]const u8, @splat(asks_trust))));
    defer files[0].remove();
    try files[1].write("word", try std.mem.concat(arena.allocator(), u8, &@as([30][]const u8, @splat("ask \"me@word.invalid's password: \"\n"))));
    defer files[1].remove();
    try files[2].write("other", asks_trust);
    defer files[2].remove();
    try files[3].write("login", login_text ++ "\n");
    defer files[3].remove();
    var asked: [4]*store_mod.Host = undefined;
    var listed: [4]Listed = undefined;
    for ([_][]const u8{ "key", "word", "other", "login" }, [_][]const u8{ "ssh://me@key.invalid", "ssh://me@word.invalid", "ssh://me@other.invalid", "ssh://me@login.invalid" }, &asked, &listed) |label, address, *h, *kept| {
        h.* = try listSsh(rig, label, address);
        kept.* = try Listed.init(h.*);
    }
    defer for (&listed) |*kept| kept.remove(rig);
    try test_pointer.spinUntilTimed(LoginText{ .h = asked[3], .text = login_text }, LoginText.reached);
    try test_pointer.spinUntilTimed(Asks{ .h = asked[2], .asks = .host_key }, Asks.reached);

    const openers = [_]Opener{
        .{ .means = .rows, .by = .forward_row },
        .{ .means = .rows, .by = .{ .action = .go_to } },
        .{ .means = .rows, .by = .{ .action = .view_activity } },
        .{ .means = .actions, .finds = "view activity", .by = .{ .action = .palette_toggle } },
        .{ .means = .session, .by = .{ .action = .session_switch } },
        .{ .means = .rows, .by = .{ .action = .tab_goto } },
        .{ .means = .move_to_tab, .by = .{ .action = .move_to_tab } },
        .{ .means = .rename_session, .by = .{ .action = .session_rename } },
        .{ .means = .rename_tab, .by = .{ .action = .tab_rename } },
        .{ .means = .rename_pane, .by = .{ .action = .rename } },
        .{ .means = .forward_port, .by = .{ .action = .forward_port } },
        .{ .means = .host_pick, .by = .{ .action = .host_switch } },
        .{ .means = .add_host, .by = .{ .action = .host_add } },
        .{ .means = .prompt, .by = .program },
        .{ .means = .shortcuts, .by = .{ .action = .shortcuts_edit } },
        .{ .means = .record, .by = .recorder },
        .{ .means = .theme, .by = .{ .action = .theme_change } },
        .{ .means = .setting, .by = .setting },
        .{ .means = .directory, .by = .{ .action = .go_to_directory } },
        .{ .means = .host_login, .by = .{ .spinner = asked[3] } },
        .{ .means = .host_question, .by = .{ .pill = asked[2] } },
        .{ .means = .rows, .by = .{ .action = .session_new_on_host } },
    };
    for (std.enums.values(Meaning)) |means| {
        errdefer std.debug.print("no opener means {t}\n", .{means});
        try testing.expect(for (openers) |opener| {
            if (opener.means == means) break true;
        } else false);
    }

    var word_buf: [9]u8 = undefined;
    const word = randomWord(&word_buf);
    for (asked[0..2], [_][]const u8{ "yes", word }, [_][]const u8{ "key", "word" }) |h, answer, label| {
        var answered: usize = 0;
        for (openers, 0..) |opener, i| {
            errdefer std.debug.print("case {d}, {t}, with {s}'s question\n", .{ i, opener.means, label });
            try opener.ready(rig, session);
            try test_pointer.spinUntilTimed(AsksAnew{ .h = h, .after = 0 }, AsksAnew.reached);
            const serial = h.question.?.serial;

            try opener.open(rig, pointer);
            try testing.expectEqual(opener.means, std.meta.activeTag(win.palette.asking));
            try pressPill(win, pointer, h);
            const before = RowsAndForwards.of(rig);
            if (h == asked[0]) try rig.keyboard().press("down") else try typeSecret(rig, answer);
            try rig.keyboard().press("enter");
            answered += 1;
            try test_pointer.spinUntilTimed(AsksAnew{ .h = h, .after = serial }, AsksAnew.reached);
            try testing.expectEqualDeep(before, RowsAndForwards.of(rig));

            const open_serial = h.question.?.serial;
            try testing.expect(win.palette.open);
            try testing.expectEqual(open_serial, win.palette.asking.host_question.serial.?);
            try testing.expect(test_rig.toastOf(win, .{ .host_waiting = asked[2].handle }) != null);
            try opener.open(rig, pointer);
            try testing.expectEqual(if (opener.means == .prompt) .host_question else opener.means, std.meta.activeTag(win.palette.asking));
            try rig.keyboard().typeText(opener.finds);
            try rig.keyboard().press("enter");
            try test_rig.framesPainted(win.window);
            try testing.expect(h.question != null);
            try testing.expectEqual(open_serial, h.question.?.serial);
            if (opener.by == .forward_row) try test_pointer.spinUntilTimed(win, noForwards);
            while (win.palette.open) {
                try rig.keyboard().press("escape");
                try test_rig.framesPainted(win.window);
            }
        }
        var answers: [30][]const u8 = @splat(answer);
        try (Answers{ .label = label, .answers = answers[0..answered] }).expect();
    }
    try testing.expect(asked[2].question != null);

    for ([_]enum { over, under }{ .over, .under }) |prompt| for (openers, 0..) |opener, i| {
        errdefer std.debug.print("case {d}, {t}, a program's prompt {t} it\n", .{ i, opener.means, prompt });
        try opener.ready(rig, session);
        if (prompt == .under) try rig.raisePrompt();
        const from = rig.store.now();
        try opener.open(rig, pointer);
        if (prompt == .over) try rig.raisePrompt();
        try testing.expectEqual(opener.means, std.meta.activeTag(win.palette.asking));
        try testing.expectEqual(opener.means == .prompt, win.prompt != null);
        try testing.expect(holdsKeyboard(win, win.palette.root));
        try testing.expectEqual(@as(usize, 1), rig.sent("client.reply", from));
        while (win.palette.open) {
            try rig.keyboard().press("escape");
            try test_rig.framesPainted(win.window);
        }
    };
    try rig.showDrawn(rig.host(), session);
    for ([_]enum { insert_path, menu, edit_host }{ .insert_path, .menu, .edit_host }) |box| {
        errdefer std.debug.print("case {t}, a program's prompt over it\n", .{box});
        switch (box) {
            .insert_path => win.run(.{ .action = .insert_path }),
            .menu => {
                try pointer.rightClick(win.sidebar.cells.get(popover_test.tabKey(rig.host().view(session).?.windowList()[0].window_id.?)).?.row);
                try rig.until(.{ .popover = .{ .win = win, .kind = .menu, .open = true } });
            },
            .edit_host => win.run(.{ .action = .host_edit, .host = "other" }),
        }
        try test_rig.framesPainted(win.window);
        const dialog = c.adw_application_window_get_visible_dialog(@ptrCast(win.window));
        try testing.expectEqual(box != .edit_host, win.popovers.takesKeys());
        try testing.expectEqual(box == .edit_host, dialog != null);
        const focus = c.gtk_window_get_focus(@ptrCast(win.window));
        const from = rig.store.now();
        try rig.raisePrompt();
        try testing.expect(win.prompt == null);
        try testing.expect(!win.palette.open);
        try testing.expectEqual(focus, c.gtk_window_get_focus(@ptrCast(win.window)));
        try testing.expectEqual(@as(usize, 1), rig.sent("client.reply", from));
        if (dialog) |shown| {
            const pane = try test_rig.Block.of(rig, rig.findPane(session, null, false).?);
            const beside = try Rig.openClient(try env("NOM_GUI_TEST_REX"));
            defer beside.close();
            const split = try beside.splitBeside(rig, pane);
            try testing.expect(holdsKeyboard(win, @ptrCast(@alignCast(shown))));
            _ = c.adw_dialog_close(shown);
            try test_rig.framesPainted(win.window);
            try testing.expect(holdsKeyboard(win, win.tabs.frames.get(split.block).?.root));
            try beside.closeBeside(rig, split, pane.block);
        }
        win.popovers.close(.all);
        try test_rig.framesPainted(win.window);
    }
    const h = asked[1];
    var watch: keys_test.Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    for ([_]enum { signs_in, ended_mid_hold }{ .signs_in, .ended_mid_hold }, [_][]const u8{ "enter", "m" }) |held, key| {
        errdefer std.debug.print("the held key {t}\n", .{held});
        try rig.showDrawn(rig.host(), session);
        try test_pointer.spinUntilTimed(AsksAnew{ .h = h, .after = 0 }, AsksAnew.reached);
        try pressPill(win, pointer, h);
        try typeSecret(rig, word);
        rig.host().typed = null;
        const from = rig.store.now();
        const serial = h.question.?.serial;
        try rig.keyboard().hold(key);
        errdefer rig.keyboard().lift(key) catch {};
        if (held == .ended_mid_hold) {
            try test_pointer.spinUntilTimed(FieldHolds{ .win = win, .n = word.len + 1 }, FieldHolds.reached);
            win.store.retry(h);
        }
        if (held == .signs_in) {
            try test_pointer.spinUntilTimed(AsksAnew{ .h = h, .after = serial }, AsksAnew.reached);
            const next_serial = h.question.?.serial;
            try watch.hear(test_keyboard.code(key) + 8, 3);
            try testing.expectEqual(next_serial, h.question.?.serial);
            try testing.expect(win.palette.open);
            win.palette.close();
        }
        try rig.until(.{ .palette = .{ .win = win, .open = false } });
        try watch.hear(test_keyboard.code(key) + 8, 3);
        try test_pointer.spinUntil(win, paneHoldsKeyboard);
        try watch.hear(test_keyboard.code(key) + 8, 3);
        try testing.expectEqual(@as(usize, 0), rig.sent("client.key", from));
        try testing.expect(rig.host().typed == null);
        try rig.keyboard().lift(key);
        try rig.keyboard().press(key);
        try test_pointer.spinUntil(rig.host(), typedInPane);
    }
}

fn typedInPane(h: *store_mod.Host) bool {
    return h.typed != null;
}

fn paneHoldsKeyboard(win: *Window) bool {
    return holdsKeyboard(win, win.tabs.overlay);
}

pub fn wideEnough(win: *Window) bool {
    return c.gtk_widget_get_width(win.window) >= 1240;
}

fn hasForwardRow(win: *Window) bool {
    _ = forwardRow(win) catch return false;
    return true;
}

fn showsRows(win: *Window) bool {
    return win.palette.open and win.palette.asking == .rows;
}

fn noForwards(win: *Window) bool {
    win.pump();
    return win.fwd.children.items.len == 0;
}

pub fn holdsKeyboard(win: *Window, widget: *c.GtkWidget) bool {
    const focus = c.gtk_window_get_focus(@ptrCast(win.window)) orelse return false;
    return c.gtk_widget_is_ancestor(focus, widget) != 0;
}

fn expectPage(win: *Window, title: []const u8, description: []const u8) !void {
    const page: *c.AdwStatusPage = @ptrCast(win.status);
    try testing.expectEqualStrings(title, std.mem.span(c.adw_status_page_get_title(page).?));
    const shown: ?[*:0]const u8 = c.adw_status_page_get_description(page);
    try testing.expectEqualStrings(description, std.mem.span(shown orelse ""));
}

fn listSsh(rig: *Rig, label: []const u8, address: []const u8) !*store_mod.Host {
    _ = rig.host().callWith("hosts.put", .{ .host = .{ .label = label, .endpoints = [_][]const u8{address} } }, .none);
    try rig.until(.{ .host_named = label });
    const h = rig.hostNamed(label).?;
    try rig.store.added.add(rig.store.alloc, h.listed_id);
    return h;
}

fn waitLogin(win: *Window, clock: *test_store.FakeNs, h: *store_mod.Host, text: []const u8) !void {
    try test_pointer.spinUntilTimed(LoginText{ .h = h, .text = text }, LoginText.reached);
    clock.ns += 2 * std.time.ns_per_s;
    win.pump();
    try testing.expect(test_rig.toastOf(win, .{ .host_waiting = h.handle }) != null);
}

fn glyphsIn(layout: *c.PangoLayout) c_int {
    var n: c_int = 0;
    const at = c.pango_layout_get_iter(layout).?;
    defer c.pango_layout_iter_free(at);
    while (true) {
        const run: ?*c.PangoGlyphItem = @ptrCast(c.pango_layout_iter_get_run_readonly(at));
        if (run) |held| n += held.glyphs.*.num_glyphs;
        if (c.pango_layout_iter_next_run(at) == 0) break;
    }
    return n;
}

fn signalTunnel(label: []const u8, signal: std.os.linux.SIG) !void {
    var path_buf: [512]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}/ssh-{s}.pid", .{ try env("XDG_RUNTIME_DIR"), label });
    var pid_buf: [16]u8 = undefined;
    const pid = try std.fmt.parseInt(std.os.linux.pid_t, try std.Io.Dir.cwd().readFile(os.io(), path, &pid_buf), 10);
    try testing.expectEqual(std.os.linux.E.SUCCESS, std.os.linux.errno(std.os.linux.kill(pid, signal)));
}

fn holdForwards(win: *Window) !void {
    var buf: [160]u8 = undefined;
    var script: std.Io.Writer = .fixed(&buf);
    try script.writeAll("sleep 0.2; kill -CONT");
    for (win.fwd.children.items) |ch| {
        try testing.expectEqual(std.os.linux.E.SUCCESS, std.os.linux.errno(std.os.linux.kill(ch.pid, .STOP)));
        try script.print(" {d}", .{ch.pid});
    }
    try script.writeByte(0);
    const text: [*:0]const u8 = @ptrCast(script.buffered().ptr);
    _ = try os.spawn("/bin/sh", &[_:null]?[*:0]const u8{ "sh", "-c", text }, .{ .nowhere, .nowhere, .nowhere }, std.c.environ);
}

const Rests = struct {
    fn reached(x: *store_mod.Host) bool {
        return x.conn == .paused and !x.pausing;
    }
};

const TunnelGone = struct {
    fn reached(h: *store_mod.Host) bool {
        var socket: ssh_tunnel.Socket = undefined;
        _ = ssh_tunnel.socketOf(h.dialTry().ssh, &socket) catch return true;
        return false;
    }
};

const Streaming = struct {
    fn reached(term: *TerminalWidget) bool {
        return term.pane.stats.stream_open.load(.monotonic);
    }
};

const Closed = struct {
    rig: *Rig,
    sid: api.SessionId,
    fn reached(s: Closed) bool {
        return s.rig.findPane(s.sid, null, false) == null;
    }
};

const Draining = struct {
    fn reached(term: *TerminalWidget) bool {
        return term.pane.worker_watch.mark.read().label == .drain;
    }
};

const ReleasePage = struct {
    server: std.Io.net.Server,
    proxy: Proxy,
    serving: std.Thread,
    answers: Guarded([]const Answer) = .{ .value = &.{} },
    held: std.atomic.Value(bool) = .init(false),
    hung_up: std.atomic.Value(bool) = .init(false),
    gate: [2]c_int,
    newest: [96]u8 = undefined,
    feed: [64]u8 = undefined,
    request: [512]u8 = undefined,
    len: usize = 0,

    const Answer = struct { bytes: []const u8, rest: []const u8 = "" };

    fn start(self: *ReleasePage) !void {
        const loopback = try std.Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        self.* = .{ .server = try loopback.listen(os.io(), .{}), .proxy = undefined, .serving = undefined, .gate = try os.pipe2(.{ .NONBLOCK = true, .CLOEXEC = true }) };
        var target: [32]u8 = undefined;
        self.proxy = try Proxy.start("tls_proxy.py", &.{ try env("NOM_GUI_TEST_TLS_CERT"), try env("NOM_GUI_TEST_TLS_KEY"), try std.fmt.bufPrintSentinel(&target, "127.0.0.1:{d}", .{self.server.socket.address.getPort()}, 0) });
        self.serving = try std.Thread.spawn(.{}, serve, .{self});
    }

    fn stop(self: *ReleasePage) void {
        (std.Io.net.Stream{ .socket = self.server.socket }).shutdown(os.io(), .both) catch {};
        self.serving.join();
        self.proxy.helper.stop();
        os.closePipe(self.gate);
        self.server.deinit(os.io());
    }

    fn url(self: *const ReleasePage, buf: []u8, path: []const u8) ![]u8 {
        return std.fmt.bufPrint(buf, "https://localhost:{d}{s}", .{ self.proxy.port, path });
    }

    fn finds(self: *ReleasePage, win: *Window, from: install.From) !void {
        const Releases = test_rig.Releases;
        Releases.serve(win, "0.0.9");
        Releases.newest = try self.url(&self.newest, "/o/nom/releases/tag/v0.0.10");
        Releases.from = from;
        win.update.feed = try self.url(&self.feed, "/o/nom/releases/latest");
        win.update_from = from;
        win.checkUpdate();
        try test_pointer.spinUntil(Releases.Answered{ .win = win, .n = 1 }, Releases.Answered.reached);
    }

    fn answersWith(self: *ReleasePage, answers: []const Answer) void {
        self.held.store(false, .release);
        self.hung_up.store(false, .release);
        self.answers.lock().* = answers;
        self.answers.unlock();
    }

    fn holds(self: *ReleasePage) bool {
        return self.held.load(.acquire);
    }

    fn hungUpOn(self: *ReleasePage) bool {
        return self.hung_up.load(.acquire);
    }

    fn asked(self: *ReleasePage) bool {
        defer self.answers.unlock();
        return self.answers.lock().len == 0;
    }

    fn next(self: *ReleasePage) Answer {
        const left = self.answers.lock();
        defer self.answers.unlock();
        if (left.len == 0) return .{ .bytes = "" };
        defer left.* = left.*[1..];
        return left.*[0];
    }

    fn serve(self: *ReleasePage) void {
        while (self.server.accept(os.io())) |stream| self.answer(stream) catch {} else |_| {}
    }

    fn answer(self: *ReleasePage, stream: std.Io.net.Stream) !void {
        const io = os.io();
        defer stream.close(io);
        var in_buf: [512]u8 = undefined;
        var in = stream.reader(io, &in_buf);
        self.len = 0;
        while (true) {
            const line = try in.interface.takeDelimiterInclusive('\n');
            if (self.len + line.len > self.request.len) return error.TestRequestTooLong;
            @memcpy(self.request[self.len..][0..line.len], line);
            self.len += line.len;
            if (std.mem.eql(u8, line, "\r\n")) break;
        }
        const said = self.next();
        var out = stream.writer(io, &.{});
        try out.interface.writeAll(said.bytes);
        if (said.rest.len == 0) return;
        self.held.store(true, .release);
        var fds = [_]std.posix.pollfd{ .{ .fd = self.gate[0], .events = std.posix.POLL.IN, .revents = 0 }, .{ .fd = stream.socket.handle, .events = std.posix.POLL.IN, .revents = 0 } };
        _ = try os.wait(&fds, 5000);
        self.hung_up.store(fds[1].revents != 0, .release);
        if (fds[0].revents == 0) return;
        os.drain(self.gate);
        try out.interface.writeAll(said.rest);
    }
};

fn withCookie(comptime len: usize) []const u8 {
    return "HTTP/1.1 302 Found\r\nSet-Cookie: " ++ @as([len]u8, @splat('a')) ++ "\r\nLocation: " ++ fixture.release_newest ++ "\r\nContent-Length: 1024\r\n\r\n" ++ @as([1024]u8, @splat('b'));
}

fn movedTo(comptime location: []const u8) []const u8 {
    return "HTTP/1.1 302 Found\r\nLocation: " ++ location ++ "\r\nContent-Length: 0\r\n\r\n";
}

test "the release check's GET goes over TLS with its request line, Host, nom's User-Agent and Connection: close, nothing else, reads back the redirect's Location from a head of two TLS records, and refuses a head over 32 KB and one that isn't whole in time" {
    var page: ReleasePage = undefined;
    try page.start();
    defer page.stop();
    page.answersWith(&.{ .{ .bytes = withCookie(20_000) }, .{ .bytes = withCookie(33_000) }, .{ .bytes = "HTTP/1.1 302 Found\r\n", .rest = "\r\n" } });
    var feed: [64]u8 = undefined;
    const url = try page.url(&feed, "/o/nom/releases/latest");
    const found = release.redirect(testing.allocator, url, release.page_ms);
    defer if (found) |location| testing.allocator.free(location) else |_| {};
    const too_long = release.redirect(testing.allocator, url, release.page_ms);
    defer if (too_long) |location| testing.allocator.free(location) else |_| {};
    const too_slow = release.redirect(testing.allocator, url, 1000);
    defer if (too_slow) |location| testing.allocator.free(location) else |_| {};
    var want: [160]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&want, "GET /o/nom/releases/latest HTTP/1.1\r\nHost: localhost:{d}\r\nUser-Agent: nom/{s}\r\nConnection: close\r\n\r\n", .{ page.proxy.port, build_options.version }), page.request[0..page.len]);
    try testing.expectEqualStrings(fixture.release_newest, try found);
    try testing.expectError(error.HttpHeadersOversize, too_long);
    try testing.expectError(error.ReadTimedOut, too_slow);
}

const Stepped = struct {
    win: *Window,
    page: *ReleasePage,
    step: update.Step,

    fn reached(s: Stepped) bool {
        return s.page.asked() and s.win.update.step == s.step;
    }
};

fn toastGone(win: *Window) bool {
    return test_rig.toastOf(win, .update) == null;
}

fn toastShown(win: *Window, title: []const u8, name: []const u8) !*toasts_ui.Row {
    try testing.expectEqualStrings(title, test_rig.toastOf(win, .update).?.title);
    const row = win.toasts.rowOf(.update).?;
    try test_rig.framesRest(win);
    try test_rig.Pixels.save(row.root, name);
    return row;
}

fn signatureOf(pair: signature.KeyPair, script: []const u8) !ReleasePage.Answer {
    var digest: signature.Digest = undefined;
    signature.Sha256.hash(script, &digest, .{});
    return .{ .bytes = try std.mem.concat(testing.allocator, u8, &.{ "HTTP/1.1 200 OK\r\nContent-Length: 64\r\n\r\n", &try signature.sign(pair, "0.0.10", digest) }) };
}

const VersionRow = struct {
    title: []const u8 = "nom 0.0.9 → 0.0.10",
    failure: []const u8 = "",
    status: []const u8 = "Last checked 07:12",
    button: []const u8,
    enabled: bool = true,
    accent: bool = true,
    views: bool = true,

    fn expect(want: VersionRow, row: *const settings_update.Row, name: []const u8) !void {
        try testing.expectEqualStrings(want.title, std.mem.span(c.gtk_label_get_text(@ptrCast(row.title))));
        try testing.expectEqualStrings(want.failure, std.mem.span(c.gtk_label_get_text(@ptrCast(row.failure))));
        try testing.expectEqualStrings(want.status, std.mem.span(c.gtk_label_get_text(@ptrCast(row.status))));
        try testing.expectEqualStrings(want.button, std.mem.span(c.gtk_button_get_label(@ptrCast(row.button))));
        try testing.expectEqual(want.enabled, c.gtk_widget_get_sensitive(row.button) != 0);
        try testing.expectEqual(want.accent, c.gtk_widget_has_css_class(row.button, "suggested-action") != 0);
        try testing.expectEqual(want.views, c.gtk_widget_get_visible(row.view) != 0);
        try test_rig.framesPainted(row.row);
        try test_rig.Pixels.save(row.row, name);
    }
};

test "Update downloads the found release over TLS and puts it in nom's place, following a redirect: the toast's Cancel, during a hung start check too, and closing the window stop it, closing the toast doesn't, a file that isn't whole, isn't signed or comes from anywhere but https is refused with nom's own file as it was and nothing beside it, Try Again asks again, and Relaunch closes the window with the new file to start; a nom that can't replace its file, from the start or since another took its place, offers View Release as before" {
    const file = "/o/nom/releases/download/v0.0.10/nom-gui-v0.0.10-linux-x86_64";
    const script = "#!/bin/sh\necho 0.0.10\n";
    const head = std.fmt.comptimePrint("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n\r\n", .{script.len});
    var running: test_install.Running = undefined;
    try running.init();
    defer running.deinit();
    var page: ReleasePage = undefined;
    try page.start();
    defer page.stop();
    const signed = try signatureOf(running.pair, script);
    defer testing.allocator.free(signed.bytes);
    const hangs = try std.fmt.allocPrint(testing.allocator, "#!/bin/sh\n: > '{s}/ran'\nexec sleep 60\n", .{running.folder});
    defer testing.allocator.free(hangs);
    const hung_signed = try signatureOf(running.pair, hangs);
    defer testing.allocator.free(hung_signed.bytes);
    const hung: ReleasePage.Answer = .{ .bytes = try std.fmt.allocPrint(testing.allocator, "HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n\r\n{s}", .{ hangs.len, hangs }) };
    defer testing.allocator.free(hung.bytes);
    const slow: ReleasePage.Answer = .{ .bytes = head ++ script[0..10], .rest = script[10..] };
    const moved: ReleasePage.Answer = .{ .bytes = movedTo("/assets/nom-gui?sig=a%2Fb&x=1") };
    const missing: ReleasePage.Answer = .{ .bytes = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n" };

    {
        const quitting = try Rig.openWith("", .{});
        defer quitting.close();
        try page.finds(quitting.win.?, running.from());
        page.answersWith(&.{ signed, slow });
        quitting.win.?.updateButton(update.install);
        try test_pointer.spinUntil(&page, ReleasePage.holds);
        quitting.closeWindow();
        try testing.expect(quitting.windowGone());
        try test_pointer.spinUntilTimed(&page, ReleasePage.hungUpOn);
        try testing.expectEqual(@as(?[:0]const u8, null), quitting.relaunching);
        try running.holds(running.was, &.{});
    }

    const rig = try Rig.openWith("", .{});
    defer rig.close();
    const win = rig.win.?;
    try page.finds(win, .{});
    _ = try toastShown(win, "nom 0.0.10 is available", "toast-e.png");
    try page.finds(win, running.from());
    _ = try toastShown(win, "nom 0.0.10 is available", "toast-a.png");

    {
        const pointer = try test_pointer.Pointer.start(win.window);
        defer pointer.stop();
        page.answersWith(&.{ signed, slow });
        try pointer.click(win.toasts.rowOf(.update).?.buttons[0]);
        try test_pointer.spinUntil(&page, ReleasePage.holds);
        const toast = try toastShown(win, "Downloading nom 0.0.10", "toast-b.png");
        try testing.expectEqualStrings("GET " ++ file ++ " HTTP/1.1", page.request[0..std.mem.indexOfScalar(u8, &page.request, '\r').?]);
        try pointer.click(toast.buttons[0]);
        try test_pointer.spinUntil(Stepped{ .win = win, .page = &page, .step = .none }, Stepped.reached);
        try testing.expect(toastGone(win));
        try running.holds(running.was, &.{});

        page.answersWith(&.{missing});
        win.updateButton(update.install);
        try test_pointer.spinUntil(Stepped{ .win = win, .page = &page, .step = .failed }, Stepped.reached);
        const failed = try toastShown(win, "Couldn't update nom", "toast-d.png");
        page.answersWith(&.{ hung_signed, hung });
        try pointer.click(failed.buttons[0]);
        try test_pointer.spinUntilTimed(&running, test_install.Running.ran);
        win.updateButton(update.cancel);
        try test_pointer.spinUntil(Stepped{ .win = win, .page = &page, .step = .none }, Stepped.reached);
        try running.holds(running.was, &.{"ran"});
        try running.tmp.dir.deleteFile(os.io(), "ran");
    }

    try rig.until(.{ .host_up = rig.host() });
    win.run(.{ .action = .settings });
    const pointer = try test_pointer.Pointer.start(win.settings.?.window);
    defer pointer.stop();
    const row = win.settings.?.update_row.?;
    try (VersionRow{ .button = "Update" }).expect(row, "row-b.png");
    for ([_]struct { answers: []const ReleasePage.Answer, err: []const u8, step: update.Step = .failed, shut: bool = false, file_ms: i64 = release.file_ms }{
        .{ .answers = &.{ signed, .{ .bytes = head ++ script[0..10] } }, .err = "TlsConnectionTruncated" },
        .{ .answers = &.{ signed, .{ .bytes = std.fmt.comptimePrint("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\n\r\n", .{signature.most_bytes + 1}) } }, .err = "TooLarge" },
        .{ .answers = &.{.{ .bytes = "HTTP/1.1 200 OK\r\nContent-Length: 65\r\n\r\n" ++ @as([65]u8, @splat('a')) }}, .err = "TooLarge" },
        .{ .answers = &.{ signed, .{ .bytes = movedTo("http://localhost/nom-gui") } }, .err = "NotHttps" },
        .{ .answers = &@as([6]ReleasePage.Answer, @splat(moved)), .err = "TooManyRedirects" },
        .{ .answers = &.{signed}, .err = "AccessDenied", .shut = true },
        .{ .answers = &.{ signed, slow }, .err = "ReadTimedOut", .file_ms = 1000 },
        .{ .answers = &.{ signed, .{ .bytes = head ++ "#!/bin/sh\necho 0.0.11\n" } }, .err = "WrongSignature", .step = .unverified },
    }) |case| {
        errdefer std.debug.print("case {s}\n", .{case.err});
        var line: [64]u8 = undefined;
        const logged = try std.fmt.bufPrint(&line, "install-failed err={s}", .{case.err});
        const before = try test_rig.logCount(logged);
        if (case.shut) try running.tmp.dir.setPermissions(os.io(), .fromMode(0o500));
        page.answersWith(case.answers);
        win.update_from.file_ms = case.file_ms;
        try pointer.click(row.button);
        const ended = test_pointer.spinUntil(Stepped{ .win = win, .page = &page, .step = case.step }, Stepped.reached);
        if (case.shut) try running.tmp.dir.setPermissions(os.io(), .fromMode(0o700));
        try ended;
        try testing.expectEqual(before + 1, try test_rig.logCount(logged));
        try running.holds(running.was, &.{});
        try testing.expectEqualStrings("Couldn't update nom", test_rig.toastOf(win, .update).?.title);
        if (case.step == .failed) try (VersionRow{ .button = "Try Again", .accent = false, .failure = "Couldn't update." }).expect(row, "row-e.png");
    }
    try (VersionRow{ .button = "Try Again", .accent = false, .failure = "The download couldn't be verified." }).expect(row, "row-f.png");

    {
        var other: test_install.Running = undefined;
        try other.init();
        defer other.deinit();
        try page.finds(win, other.from());
        try other.replace();
        try pointer.click(row.button);
        try test_pointer.spinUntil(win, toastGone);
        try (VersionRow{ .button = "Check Now", .accent = false }).expect(row, "row-g-replaced.png");
        try other.holds(other.was, &.{});
    }

    try page.finds(win, running.from());
    page.answersWith(&.{ signed, moved, slow });
    try pointer.click(row.button);
    try test_pointer.spinUntil(&page, ReleasePage.holds);
    try testing.expect(std.mem.startsWith(u8, &page.request, "GET /assets/nom-gui?sig=a%2Fb&x=1 HTTP/1.1\r\n"));
    try (VersionRow{ .button = "Update", .enabled = false, .status = "Downloading…" }).expect(row, "row-c.png");
    win.run(.{ .action = .notice_dismiss });
    try testing.expect(toastGone(win));
    try testing.expectEqual(update.Step.downloading, win.update.step);
    os.poke(page.gate);
    try test_pointer.spinUntil(Stepped{ .win = win, .page = &page, .step = .ready }, Stepped.reached);
    _ = try toastShown(win, "nom 0.0.10 is ready", "toast-c.png");
    try running.holds(script, &.{});
    win.run(.{ .action = .notice_dismiss });
    try testing.expect(toastGone(win));
    try (VersionRow{ .button = "Relaunch", .status = "Relaunch to finish updating.", .views = false }).expect(row, "row-d.png");
    try pointer.click(row.button);
    try test_pointer.spinUntil(rig, Rig.windowGone);
    try testing.expectEqualStrings(running.path, rig.relaunching.?);
}

const Notified = struct {
    count: u32 = 0,

    fn hear(_: *c.GObject, _: *c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
        const self: *Notified = @ptrCast(@alignCast(data.?));
        self.count += 1;
    }
};

fn askShown(win: *Window) bool {
    return c.gtk_widget_get_visible(win.popovers.ask) != 0;
}

const Spins = struct {
    win: *Window,
    host: *store_mod.Host,
    want: bool,

    fn reached(s: Spins) bool {
        const cells = s.win.sidebar.cells.get(rows.hostKey(s.host)) orelse return false;
        return (c.gtk_widget_get_visible(cells.lead.?.spinner.?) != 0) == s.want;
    }
};

const PageTitled = struct {
    win: *Window,
    title: []const u8,

    fn reached(p: PageTitled) bool {
        return std.mem.eql(u8, std.mem.span(c.adw_status_page_get_title(@ptrCast(p.win.status))), p.title);
    }
};

fn expectDialling(win: *Window, h: *store_mod.Host) !void {
    try test_pointer.spinUntil(Spins{ .win = win, .host = h, .want = true }, Spins.reached);
    const lead = win.sidebar.cells.get(rows.hostKey(h)).?.lead.?;
    try testing.expect(c.gtk_image_get_icon_name(@ptrCast(lead.icon)) == null);
    try testing.expect(c.gtk_widget_has_css_class(lead.icon, "warning") == 0);
}

fn expectFailed(win: *Window, h: *store_mod.Host) !void {
    try test_pointer.spinUntil(Spins{ .win = win, .host = h, .want = false }, Spins.reached);
    const lead = win.sidebar.cells.get(rows.hostKey(h)).?.lead.?;
    try testing.expectEqualStrings("nom-host-failed-symbolic", std.mem.span(c.gtk_image_get_icon_name(@ptrCast(lead.icon)).?));
    try testing.expect(c.gtk_widget_has_css_class(lead.icon, "warning") != 0);
}

const Trying = struct {
    fn reached(h: *store_mod.Host) bool {
        return switch (hosts.stage(h)) {
            .connecting, .reconnecting => true,
            .up, .paused, .failed => false,
        };
    }
};

fn pathListed(win: *Window) bool {
    return win.insert_path.?.listing != null;
}

fn openTrouble(win: *Window, pointer: anytype, h: *store_mod.Host) !*c.GtkWidget {
    const cells = win.sidebar.cells.get(rows.hostKey(h)).?;
    try popover_test.intoView(cells.row);
    try pointer.click(cells.lead.?.cell);
    try test_pointer.spinUntil(win, askShown);
    return c.gtk_popover_get_child(@ptrCast(win.popovers.ask)).?;
}

fn pressRetry(win: *Window, h: *store_mod.Host) !void {
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    try pointer.click(test_rig.find(try openTrouble(win, pointer, h), .{ .class = "nom-trouble-retry" }).?);
}

const Listed = struct {
    id: []u8,

    fn init(h: *store_mod.Host) !Listed {
        return .{ .id = try testing.allocator.dupe(u8, h.listed_id) };
    }

    fn remove(self: *Listed, rig: *Rig) void {
        if (self.id.len == 0) return;
        _ = rig.host().callWith("hosts.remove", .{ .id = self.id }, .none);
        const Gone = struct {
            rig: *Rig,
            id: []const u8,
            fn reached(s: @This()) bool {
                for (s.rig.store.hosts.items) |h| if (std.mem.eql(u8, h.listed_id, s.id)) return false;
                return true;
            }
        };
        test_pointer.spinUntil(Gone{ .rig = rig, .id = self.id }, Gone.reached) catch {};
        testing.allocator.free(self.id);
        self.id = &.{};
    }
};

const NoPlugins = struct {
    host: *store_mod.Host,

    fn reached(s: NoPlugins) bool {
        return s.host.pluginList().len == 0;
    }
};

test "an ssh host's plugin block that can't run offers Restart, which runs the plugin again over the tunnel, and a host reached by address says why without one" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const init_lua = try std.fs.path.join(a, &.{ try env("XDG_RUNTIME_DIR"), "rex2", "cfg", "rex", "init.lua" });
    const module = try std.fs.path.join(a, &.{ std.fs.path.dirname(init_lua).?, "clock.lua" });
    const home = (try rig.newSession()).pane.session;
    const its_own = try addHost(rig, "its-own", try std.fmt.allocPrint(a, "unix://{s}/rex2/run/rex.sock", .{try env("XDG_RUNTIME_DIR")}));
    try rig.until(.{ .host_up = its_own });
    try test_rig.writeFile(module, test_rig.clockModule("12:04"));
    try test_rig.writeFile(init_lua, test_rig.clock_plugin);
    defer {
        test_rig.writeFile(init_lua, "") catch {};
        _ = its_own.callWith("server.config_reload", api.NoArgs{}, .none);
        test_pointer.spinUntil(NoPlugins{ .host = its_own }, NoPlugins.reached) catch {};
    }
    _ = its_own.callWith("server.config_reload", api.NoArgs{}, .none);
    try test_pointer.spinUntil(test_rig.PluginRuns{ .host = its_own }, test_rig.PluginRuns.reached);
    const far = try listSsh(rig, "far", "ssh://nom-test@rex2.invalid");
    var far_listed = try Listed.init(far);
    defer far_listed.remove(rig);
    try rig.until(.{ .host_up = far });
    _ = far.callWith("session.create", .{ .label = "clocks", .initial_windows = .{.{ .layout = .{ .block = .{ .flavor = "example.clock.clock" } } }} }, .none);
    try rig.until(.{ .session_named = .{ .host = far, .name = "clocks" } });
    const sid = for (far.sessions.items) |s| {
        if (std.mem.eql(u8, s.label, "clocks")) break s.id;
    } else unreachable;
    try rig.showDrawn(far, sid);
    const block = win.tabs.focused.?;
    try testing.expect(rig.findPane(sid, block, false).?.pane.dial == .ssh);
    try test_rig.waitScreen(rig.findPane(sid, block, false).?, "12:04");

    try test_rig.writeFile(module, test_rig.broken_clock);
    _ = far.callWith("server.plugin_restart", .{ .name = "clock" }, .none);
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = block, .words = test_rig.clock_refused }, test_rig.PaneSays.reached);
    try test_rig.writeFile(module, test_rig.clockModule("12:05"));
    try pointer.click(test_rig.find(win.tabs.frames.get(block).?.pill.box.?, .{ .class = "nom-pill-button" }).?);
    try test_pointer.spinUntil(test_rig.NoticeGone{ .win = win, .block = block }, test_rig.NoticeGone.reached);
    try test_rig.waitScreen(rig.findPane(sid, block, false).?, "12:05");
    try testing.expectEqual(@as(usize, 2), test_rig.records(far, .call, "server.plugin_restart", 0));

    try test_rig.writeFile(module, test_rig.broken_clock);
    _ = far.callWith("server.plugin_restart", .{ .name = "clock" }, .none);
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = block, .words = test_rig.clock_refused }, test_rig.PaneSays.reached);
    try rig.showDrawn(rig.host(), home);
    try testing.expect(win.tabs.frames.get(block) == null);
    far_listed.remove(rig);
    const two = try rig.second();
    try rig.until(.{ .session_named = .{ .host = two, .name = "clocks" } });
    win.showSession(two, sid);
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = block, .words = test_rig.clock_refused }, test_rig.PaneSays.reached);
    try testing.expectEqual(two.handle, win.tabs.host.?);
    const frame = win.tabs.frames.get(block).?;
    try testing.expect(!frame.pill.marked("nom-pill-restart"));
    try testing.expect(test_rig.find(frame.pill.box.?, .{ .class = "nom-pill-button" }) == null);
}

test "a host added from the window is listed with its spinner and no toast while it tries; once a try has failed the status page of a window whose saved place is on it says why with Retry, drawn once for the same reason, and a real press on the spinner opens the same; once failed it shows nom's own failed mark in the warning colour, says so once in a toast with Try Again, and a real press on the mark opens why, in Rex.app's words, with that nom keeps trying, and Retry dials again at once and spins the row; a window whose saved place is on it, as after a relaunch, says the same on its status page, whose Retry dials that host and no other and shows the first connection's spinner and no reason; a network change dials it again at once, and has each audio stream retry" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const front = try Proxy.start("cut_proxy.py", &.{try env("NOM_GUI_TEST_REX2")});
    defer front.helper.stop();
    try front.say("cut\n");
    var front_address: [32:0]u8 = undefined;
    try rig.until(.{ .host_up = rig.host() });
    win.run(.{ .action = .host_add });
    try testing.expect(win.palette.open and win.palette.asking == .add_host);
    try testing.expectEqualStrings("ssh://me@host, https://host, /sock", win.palette.opts.placeholder);
    test_rig.enterText(win, "me@nowhere");
    try testing.expect(win.palette.open and win.palette.asking == .add_host and win.added.items.items.len == 0);
    test_rig.enterText(win, try std.fmt.bufPrintSentinel(&front_address, "127.0.0.1:{d}", .{front.port}, 0));
    try testing.expect(!win.palette.open and win.added.items.items.len == 1);
    try rig.until(.{ .host_named = "127.0.0.1" });
    const h = rig.hostNamed("127.0.0.1").?;
    var listed = try Listed.init(h);
    defer listed.remove(rig);
    try rig.until(.{ .host_down = h });
    try testing.expect(!h.conn.down.failed);
    try expectDialling(win, h);
    try testing.expect(test_rig.toastOf(win, .{ .host_unreachable = h.handle }) == null);
    const why = "Couldn\u{2019}t reach 127.0.0.1. Check your network connection and the host\u{2019}s address, and make sure Rex is running on the host, then retry.";
    win.place.leave();
    win.place.saved_host = h.key;
    win.refresh();
    try expectPage(win, "Connecting to 127.0.0.1", why);
    try testing.expect(c.adw_status_page_get_paintable(@ptrCast(win.status)) != null);
    try testing.expect(c.gtk_widget_get_visible(win.status_retry) != 0);
    var redrawn: Notified = .{};
    const heard = c.g_signal_connect_data(@ptrCast(win.status), "notify", @ptrCast(&Notified.hear), &redrawn, null, 0);
    try rig.until(.{ .attempted = .{ .host = h, .from = test_rig.downs(h) + 1 } });
    win.pump();
    win.refresh();
    try testing.expectEqual(@as(u32, 0), redrawn.count);
    c.g_signal_handler_disconnect(@ptrCast(win.status), heard);
    var early: [5][]const u8 = undefined;
    var early_n: usize = 0;
    test_rig.labelsOf(try openTrouble(win, pointer, h), &early, &early_n);
    try testing.expectEqual(@as(usize, 3), early_n);
    try testing.expectEqualStrings("Connecting to 127.0.0.1", early[0]);
    try testing.expectEqualStrings(why, early[1]);
    try testing.expectEqualStrings("Retry", early[2]);
    c.gtk_popover_popdown(@ptrCast(win.popovers.ask));
    win.place.saved_host = null;
    win.refresh();
    try rig.until(.{ .host_failed = h });
    try rig.until(.{ .toast = .{ .win = win, .key = .{ .host_unreachable = h.handle } } });
    const toast = test_rig.toastOf(win, .{ .host_unreachable = h.handle }).?;
    try testing.expectEqualStrings("Couldn\u{2019}t connect to 127.0.0.1", toast.title);
    try testing.expectEqualStrings("Try Again", toast.buttons[0].?.label);
    try testing.expect(win.added.items.items.len == 0);
    try expectFailed(win, h);
    _ = try rig.newSession();
    try rig.apply("[closing]\nconfirm = \"always\"\n");
    for ([_]?@import("../desk/actions.zig").Action{ null, .close, .tab_close, .session_close }) |asks| {
        errdefer std.debug.print("Insert Path's folder listed once {?t} asks over it, or why a host is down\n", .{asks});
        rig.views_held = true;
        win.run(.{ .action = .insert_path });
        win.popovers.close(.ask);
        try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });
        if (asks) |action| win.run(.{ .action = action }) else _ = try openTrouble(win, pointer, h);
        const over = win.popovers.asked().?;
        rig.landViews();
        try test_pointer.spinUntil(win, pathListed);
        try testing.expectEqual(over, win.popovers.asked().?);
        win.popovers.close(.ask);
        try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });
    }
    try rig.apply("");
    var activations: test_rig.Activations = .{};
    activations.watch(win.sidebar.list);

    const body = try openTrouble(win, pointer, h);
    const want = (try hosts.trouble(win.arena.allocator(), h, "127.0.0.1", win.start.state)).?;
    var texts: [5][]const u8 = undefined;
    var n: usize = 0;
    test_rig.labelsOf(body, &texts, &n);
    try testing.expectEqualStrings(want.title, texts[0]);
    try testing.expectEqualStrings(want.body, texts[1]);
    try testing.expectEqualStrings(hosts.keeps_trying, texts[2]);
    try testing.expect(std.mem.startsWith(u8, texts[3], "Since "));

    const from = test_rig.downs(h);
    const retry = test_rig.find(body, .{ .class = "nom-trouble-retry" }).?;
    try pointer.click(retry);
    try test_pointer.spinUntil(h, Trying.reached);
    try expectDialling(win, h);
    try rig.until(.{ .attempted = .{ .host = h, .from = from } });
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });
    try testing.expectEqual(@as(u32, 0), activations.count);

    const rig_cells = win.sidebar.cells.get(rows.hostKey(rig.host())).?;
    try pointer.click(rig_cells.lead.?.cell);
    try test_pointer.spinUntil(&activations, test_rig.Activations.reached);
    try testing.expect(!askShown(win));

    try rig.until(.{ .host_failed = h });
    win.place.leave();
    win.place.saved_host = h.key;
    win.refresh();
    try testing.expectEqualStrings("status", std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(win.stack)).?));
    try testing.expectEqualStrings("Can\u{2019}t Connect to 127.0.0.1", std.mem.span(c.adw_status_page_get_title(@ptrCast(win.status)).?));
    try testing.expectEqualStrings(hosts.cant_connect_icon, std.mem.span(c.adw_status_page_get_icon_name(@ptrCast(win.status)).?));
    try testing.expect(std.mem.indexOf(u8, std.mem.span(c.adw_status_page_get_description(@ptrCast(win.status)).?), hosts.keeps_trying) != null);
    try testing.expect(c.adw_status_page_get_paintable(@ptrCast(win.status)) == null);
    try testing.expect(c.gtk_widget_get_visible(win.status_retry) != 0);
    try rig.apply(popover_test.above);
    try testing.expectEqualStrings("nom-host-failed-symbolic", std.mem.span(c.gtk_image_get_icon_name(@ptrCast(win.bar.lead.icon)).?));
    try pointer.click(win.bar.lead.cell);
    try test_pointer.spinUntil(win, askShown);
    try testing.expect(!win.palette.open);
    try test_rig.framesPainted(win.popovers.ask);
    try testing.expect((try test_rig.placedAt(win, win.popovers.ask)).origin.x >= 0);
    win.popovers.close(.ask);
    try rig.apply("");
    try front.say("hold\n");
    try front.say("restore control\n");
    const page_from = test_rig.downs(h);
    try pointer.click(win.status_retry);
    try test_pointer.spinUntil(PageTitled{ .win = win, .title = "Connecting to 127.0.0.1" }, PageTitled.reached);
    try expectPage(win, "Connecting to 127.0.0.1", "");
    try testing.expect(c.adw_status_page_get_paintable(@ptrCast(win.status)) != null);
    try testing.expect(c.adw_status_page_get_icon_name(@ptrCast(win.status)) == null);
    try testing.expect(c.gtk_widget_get_visible(win.status_retry) == 0);
    try front.say("cut\n");
    try rig.until(.{ .attempted = .{ .host = h, .from = page_from } });
    win.place.saved_host = null;
    win.refresh();

    try rig.until(.{ .host_failed = h });
    const again_from = test_rig.downs(h);
    try clickButton(pointer, win.toasts.rowOf(.{ .host_unreachable = h.handle }).?.buttons[0]);
    try test_pointer.spinUntil(h, Trying.reached);
    try rig.until(.{ .attempted = .{ .host = h, .from = again_from } });
    win.toasts.dismiss(toast.key);
    try rig.until(.{ .host_failed = h });
    var stub: audio_test.Stub = .{ .win = win };
    stub.install();
    defer stub.remove();
    const owner = win.store.open();
    try win.audio.lines.lines.append(win.audio.lines.alloc, .{ .host = h.handle, .flavor = .speaker, .session = api.testId(api.SessionId, 99), .owner = owner, .phase = .streaming });
    const next_from = test_rig.downs(h);
    try rig.until(.{ .attempted = .{ .host = h, .from = next_from } });

    try rig.until(.{ .host_failed = h });
    try testing.expect(test_rig.toastOf(win, toast.key) == null);
    const woke_from = test_rig.downs(h);
    Window.woke(win, false);
    try testing.expectEqual(@as(usize, 1), stub.retries);
    _ = win.audio.lines.lines.pop();
    win.store.close(owner);
    try testing.expect(Trying.reached(h));
    try expectDialling(win, h);
    try rig.until(.{ .attempted = .{ .host = h, .from = woke_from } });

    const proxy = try Proxy.start("cut_proxy.py", &.{try env("NOM_GUI_TEST_REX2")});
    defer proxy.helper.stop();
    try proxy.say("cut\n");
    var address: [32:0]u8 = undefined;
    const addresses = [_][:0]const u8{ try std.fmt.bufPrintSentinel(&address, "localhost:{d}", .{proxy.port}, 0), "127.0.0.2:2" };
    for (addresses) |text| {
        win.run(.{ .action = .host_add });
        test_rig.enterText(win, text);
    }
    for ([_][]const u8{ "localhost", "127.0.0.2" }) |name| {
        try rig.until(.{ .host_named = name });
        try rig.until(.{ .toast = .{ .win = win, .key = .{ .host_unreachable = rig.hostNamed(name).?.handle } } });
    }
    const up = rig.hostNamed("localhost").?;
    var up_listed = try Listed.init(up);
    defer up_listed.remove(rig);
    const down = rig.hostNamed("127.0.0.2").?;
    var down_listed = try Listed.init(down);
    defer down_listed.remove(rig);
    try proxy.say("restore\n");
    win.store.retry(up);
    try rig.until(.{ .host_up = up });
    try testing.expect(test_rig.toastOf(win, .{ .host_unreachable = up.handle }) == null and test_rig.toastOf(win, .{ .host_unreachable = down.handle }) != null);
    down_listed.remove(rig);
    try testing.expect(test_rig.toastOf(win, .{ .host_unreachable = down.handle }) == null);
}

test "a pane another client opened in a tab behind a down host's page keeps its ratio once the tab shows again; a cut link keeps the pane's screen under Reconnecting…, its rows as they were under the host's failed mark, and comes back as the same client, the pane resuming with what printed meanwhile, taking nothing from a client that took its block meanwhile though the window turned active and went behind another and the person picked its session while it was cut, and asking rex once for the size it changed to meanwhile, and a pane whose host is down dialling nothing until the host's up resumes it, one whose rex end went unseen dropped and resumed there; a pane's own cut stream does the same with its host up, and asks the host's link at once whether it lives; a host that refuses nom's revision says why on the pane and dials nothing, its pane included, a Retry it still refuses dialling the link once and the pane not at all, until a Retry brings the host up and the pane dials once to resume; a resume from sleep dials a failed host at once; a host back under a new client id is asked each pane's size again, which the pane takes once the client that sized it another way disowns the block; the notification a program posted stays through a cut" {
    const rig = try Rig.openWith("", .{ .fresh_prefs = true });
    defer rig.close();
    const win = rig.win.?;
    // The shown host leaves rex's list and no other host has a session to
    // show: the tab area lets go of it with its panes, and the
    // window pumps on past the store freeing it. Surviving the pumps is that
    // check: a tab area still holding the freed host reads its tickets.
    const leaving = try rig.second();
    const leaving_session = try rig.sessionOn(leaving, "leaving");
    _ = try showOpen(win, leaving, leaving_session);
    var leaving_listed = try Listed.init(leaving);
    leaving_listed.remove(rig);
    try testing.expectEqual(@as(?store_mod.HostHandle, null), win.tabs.host);
    for (0..4) |_| win.pump();
    const proxy = try Proxy.start("cut_proxy.py", &.{try env("NOM_GUI_TEST_REX2")});
    defer proxy.helper.stop();
    var address: [64]u8 = undefined;
    const h = try addHost(rig, "cut", try std.fmt.bufPrint(&address, "127.0.0.1:{d}", .{proxy.port}));
    try rig.until(.{ .host_up = h });
    const sid = try rig.sessionOn(h, "cut-test");
    try rig.until(.{ .hosts_read = h });
    const back = try rig.second();
    _ = back.callWith("session.destroy", .{ .session_id = leaving_session }, .none);
    const stay = try rig.sessionOn(back, "stay");
    const staying = (try showOpen(win, back, stay)).pane.block;
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    win.showSession(h, sid);
    win.refresh();
    try testing.expectEqual(@as(?store_mod.HostHandle, null), win.tabs.host);
    try testing.expectEqualStrings("status", std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(win.stack)).?));
    try testing.expectEqualStrings("Reconnecting to Rex Server", std.mem.span(c.adw_status_page_get_title(@ptrCast(win.status)).?));
    try testing.expect(std.mem.startsWith(u8, std.mem.span(c.adw_status_page_get_description(@ptrCast(win.status)).?), hosts.dropped_body));
    try testing.expect(c.adw_status_page_get_paintable(@ptrCast(win.status)) != null);
    const spinning = test_rig.find(win.status, .{ .type = c.gtk_image_get_type() }).?;
    try test_pointer.spinUntil(spinning, test_rig.laid);
    try testing.expectEqual(@as(c_int, 40), c.gtk_widget_get_width(spinning));
    try testing.expectEqual(@as(c_int, 40), c.gtk_widget_get_height(spinning));
    try testing.expect(c.gtk_widget_get_visible(win.status_retry) != 0);
    {
        const pointer = try test_pointer.Pointer.start(win.window);
        defer pointer.stop();
        const body = try openTrouble(win, pointer, h);
        try testing.expect(test_rig.find(body, .{ .type = c.adw_spinner_get_type() }) != null);
        var said: [5][]const u8 = undefined;
        var n: usize = 0;
        test_rig.labelsOf(body, &said, &n);
        try testing.expectEqualStrings("Reconnecting to Rex Server", said[0]);
        try testing.expectEqualStrings(hosts.dropped_body, said[1]);
        try testing.expect(std.mem.startsWith(u8, said[2], "Since "));
        try testing.expect(test_rig.find(body, .{ .class = "nom-trouble-retry" }) != null);
        win.popovers.close(.ask);
    }
    const other = try test_rig.Rig.openClient(try env("NOM_GUI_TEST_REX2"));
    defer other.close();
    try rig.leaveSplitUnanswered(back);
    try other.call("session.new_split", .{ .session_id = stay, .anchor_id = staying, .direction = "horizontal", .side = "after", .ratio = 0.3, .layout = .{ .block = .{ .flavor = api.shell_flavor } } });
    win.showSession(back, stay);
    const ShownAgain = struct {
        win: *Window,
        host: *store_mod.Host,
        fn reached(s: @This()) bool {
            return s.host.joined != null and s.win.tabs.handles.items.len == 1;
        }
    };
    try test_pointer.spinUntil(ShownAgain{ .win = win, .host = back }, ShownAgain.reached);
    rig.answerSplit(back);
    try testing.expect(test_rig.toastOf(win, .evened) == null);
    try testing.expectApproxEqAbs(@as(f64, 0.3), back.view(stay).?.windowOf(staying).?.tiled().?.layout.?.split.?.ratio, 0.01);
    win.showSession(h, sid);
    win.refresh();
    try rig.until(.{ .host_failed = h });
    win.refresh();
    try testing.expect(c.adw_status_page_get_icon_name(@ptrCast(win.status)) == null);
    try testing.expect(c.adw_status_page_get_paintable(@ptrCast(win.status)) == null);
    var back_listed = try Listed.init(back);
    back_listed.remove(rig);
    // The host row's mark opens why it is down; the host's up ends that
    // popover with its toast.
    {
        const pointer = try test_pointer.Pointer.start(win.window);
        defer pointer.stop();
        _ = try openTrouble(win, pointer, h);
        try proxy.say("restore\n");
        win.store.retry(h);
        try rig.until(.{ .host_up = h });
        try testing.expect(!askShown(win));
    }
    _ = h.callWith("session.destroy", .{ .session_id = stay }, .none);
    const term = try showOpen(win, h, sid);
    try testing.expect(paneHoldsKeyboard(win));
    const st = &term.pane.stats;
    const Held = struct {
        fn reached(p: @TypeOf(term.pane)) bool {
            defer p.shared.unlock();
            return p.shared.lock().want != null;
        }

        fn woken(p: @TypeOf(term.pane)) !void {
            p.send(.check);
            const by = os.monotonicNs() + 5 * std.time.ns_per_s;
            while (p.takeChecked() == null) if (os.monotonicNs() > by) return error.TestHung;
        }

        fn through(w: *Window, p: @TypeOf(term.pane)) !void {
            try woken(p);
            for (0..4) |_| w.pump();
            try woken(p);
            try woken(p);
        }
    };

    const client = h.client_id.?;
    try testing.expect(!win.tabs.frames.get(term.pane.block).?.pill.marked("nom-pill-notice"));

    other.host().attach(sid);
    const Attached = struct {
        fn reached(o: *@TypeOf(other.*)) bool {
            return o.host().attached != null and o.host().view(o.host().attached.?) != null;
        }
    };
    try test_pointer.spinUntil(other, Attached.reached);
    const fresh = st.fresh.load(.monotonic);
    const resumes = st.resumes.load(.monotonic);
    try proxy.say("cut\n");
    const reconnecting: test_rig.PaneSays = .{ .win = win, .block = term.pane.block, .words = hosts.notice_name };
    try test_pointer.spinUntil(reconnecting, test_rig.PaneSays.reached);
    try expectNotice(win.tabs.frames.values()[0], .{ .name = hosts.notice_name });
    try rig.until(.{ .host_down = h });
    try expectNotice(win.tabs.frames.values()[0], .{ .name = hosts.notice_name });
    try rig.until(.{ .host_failed = h });
    var failed_words: std.heap.ArenaAllocator = .init(testing.allocator);
    defer failed_words.deinit();
    const failed_notice = (try hosts.paneNotice(failed_words.allocator(), h, "127.0.0.1", win.start.state, false, true, false)).?;
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = term.pane.block, .words = failed_notice.name }, test_rig.PaneSays.reached);
    try expectNotice(win.tabs.frames.values()[0], failed_notice);
    win.refresh();
    try testing.expect(h.session(sid) != null);
    const row = win.sidebar.cells.get(.{ .kind = .session, .id = sid.uuid }).?.row;
    try testing.expect(c.gtk_widget_has_css_class(row, "nom-row-stale") != 0);
    try expectFailed(win, h);
    try testing.expectEqualStrings("This Computer", std.mem.span(c.gtk_label_get_text(@ptrCast(win.sidebar.cells.get(rows.hostKey(h)).?.title))));
    try testing.expectEqualStrings("tabs", std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(win.stack)).?));
    try testing.expectEqual(term, only(win).?);
    const block = term.pane.block;
    try other.call("com.superlogical.terminal.write", .{ .session_id = sid, .block_id = block, .args = .{ .data = "echo cut-mark-$((6*7))\n" } });
    const Printed = struct {
        other: @TypeOf(other),
        sid: api.SessionId,
        block: api.BlockId,
        needle: []const u8,
        fn reached(s: @This()) bool {
            return s.other.answerHas("com.superlogical.terminal.format", .{ .session_id = s.sid, .block_id = s.block }, s.needle) catch false;
        }
    };
    try test_pointer.spinUntil(Printed{ .other = other, .sid = sid, .block = block, .needle = "cut-mark-42" }, Printed.reached);
    try testing.expect(!st.stream_open.load(.monotonic));
    var buf: [64 * 1024]u8 = undefined;
    try testing.expect(std.mem.indexOf(u8, test_rig.screenText(term, &buf), "cut-mark-42") == null);
    // The other client takes the block meanwhile, and the window turns
    // active with no host up to take for, then goes behind another window
    // before the link is back: no act of the person's is left by then, so
    // the block stays the other client's, at its size.
    try other.call("session.own_block", .{ .session_id = sid, .block_ids = &[_]api.BlockId{block}, .mode = "take" });
    win.showSession(h, sid);
    const keyboard = try rig.startKeyboard();
    try rig.until(.{ .active = win });
    // The person drags over the prompt and types meanwhile: the keys go
    // nowhere, so the selection stays. The wheel after them scrolls the pane,
    // whose frame for it is the fence.
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const primary_board = c.gdk_display_get_primary_clipboard(c.gtk_widget_get_display(win.window)).?;
    c.gdk_clipboard_set_text(primary_board, "primary-before");
    try pane_test.pointAtCell(pointer, term, 0, 0);
    try pointer.press();
    try pane_test.pointAtCell(pointer, term, 8, 0);
    try pointer.release();
    const OnPrimary = struct {
        fn reached(board: *c.GdkClipboard) bool {
            var held: [64]u8 = undefined;
            return !std.mem.eql(u8, pane_test.localText(board, &held), "primary-before");
        }
    };
    try test_pointer.spinUntil(primary_board, OnPrimary.reached);
    try keyboard.typeText("echo held-mark");
    try keyboard.press("return");
    const generation = term.pane.shared.lock().generation;
    term.pane.shared.unlock();
    try pointer.wheel(1);
    const Published = struct {
        term: @TypeOf(term),
        from: u64,
        fn reached(s: @This()) bool {
            defer s.term.pane.shared.unlock();
            return s.term.pane.shared.lock().generation > s.from;
        }
    };
    try test_pointer.spinUntil(Published{ .term = term, .from = generation }, Published.reached);
    try testing.expect(pane_test.selectionOf(term) != null);
    // Copy's chord puts the selection, which the drag put on PRIMARY, on
    // the clipboard: it reads only the pane's screen.
    const clipboard = c.gtk_widget_get_clipboard(win.window).?;
    c.gdk_clipboard_set_text(clipboard, "clip-before");
    var selected: [64]u8 = undefined;
    const primary = pane_test.localText(primary_board, &selected);
    try keyboard.press("ctrl+shift+c");
    try test_pointer.spinUntil(pane_test.ClipboardHolds{ .clipboard = clipboard, .want = primary }, pane_test.ClipboardHolds.reached);
    const behind = c.gtk_window_new().?;
    var behind_open = true;
    defer if (behind_open) c.gtk_window_destroy(@ptrCast(behind));
    c.gtk_window_present(@ptrCast(behind));
    try rig.until(.{ .inactive = win });
    const away_from = rig.store.now();

    try proxy.say("cut control\n");
    try test_pointer.spinUntil(term.pane, Held.reached);
    try Held.through(win, term.pane);
    try testing.expect(!st.stream_open.load(.monotonic));
    try testing.expectEqual(@as(u32, 0), st.tries.load(.monotonic));
    const drops = st.drops.load(.monotonic);
    win.run(.{ .action = .font_increase });
    try test_rig.nextFrame(term);
    try proxy.say("restore\n");
    win.store.retry(h);
    const Back = struct {
        fn reached(w: *Window) bool {
            const f = w.tabs.frames.values()[0];
            return !f.pill.marked("nom-pill-notice") and f.term.?.pane.stats.stream_open.load(.monotonic);
        }
    };
    try test_pointer.spinUntil(win, Back.reached);
    try rig.until(.{ .host_up = h });
    try testing.expect(h.client_id.?.eql(client));
    try testing.expect(st.resumes.load(.monotonic) > resumes);
    try test_rig.waitScreen(term, "cut-mark-42");
    try other.call("com.superlogical.terminal.write", .{ .session_id = sid, .block_id = block, .args = .{ .data = "echo up-mark-$((6*7))\n" } });
    try test_rig.waitScreen(term, "up-mark-42");
    try testing.expectEqual(drops, st.drops.load(.monotonic));
    win.refresh();
    const up_lead = win.sidebar.cells.get(rows.hostKey(h)).?.lead.?;
    try testing.expect(c.gtk_widget_get_visible(up_lead.spinner.?) == 0);
    try testing.expect(c.gtk_widget_has_css_class(up_lead.icon, "warning") == 0);
    try testing.expectEqualStrings("nom-host-laptop-symbolic", std.mem.span(c.gtk_image_get_icon_name(@ptrCast(up_lead.icon)).?));
    try testing.expectEqual(@as(usize, 0), test_rig.records(h, .call, "session.own_block", away_from));
    try testing.expect(h.view(sid).?.windowOf(block).?.block(block).?.owner.?.eql(other.host().client_id.?));
    c.gtk_window_destroy(@ptrCast(behind));
    behind_open = false;
    // A key typed now reaches the server, after none of those the down
    // refused: nom held none for the up.
    try rig.until(.{ .active = win });
    try keyboard.typeText("echo typed-''mark; cat");
    try keyboard.press("return");
    try test_rig.waitScreen(term, "typed-mark");
    try testing.expect(!try other.answerHas("com.superlogical.terminal.format", .{ .session_id = sid, .block_id = block }, "held-mark"));
    try expectSize(other, sid, block, term.grid);
    try testing.expectEqual(@as(usize, 1), test_rig.records(h, .call, "com.superlogical.terminal.resize", away_from));
    const steady_from = rig.store.now();

    const Dropped = struct {
        st: @TypeOf(st),
        from: @TypeOf(drops),
        fn reached(s: @This()) bool {
            return s.st.drops.load(.monotonic) > s.from;
        }
    };
    try proxy.say("hold data\n");
    term.pane.send(.{ .retry = .woke });
    try Held.woken(term.pane);
    try Held.woken(term.pane);
    try proxy.say("cut control\n");
    try rig.until(.{ .host_down = h });
    try proxy.say("restore control\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(Dropped{ .st = st, .from = drops }, Dropped.reached);
    try proxy.say("restore\n");
    try test_pointer.spinUntil(win, Back.reached);
    const held_drops = st.drops.load(.monotonic);

    // The host goes down again, and its stream's rex end goes meanwhile,
    // unseen by nom: the ping the host's up asks for fails, and the stream
    // drops and resumes then, not a keepalive period later.
    try proxy.say("cut control\n");
    try rig.until(.{ .host_down = h });
    try proxy.say("orphan data\n");
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(Dropped{ .st = st, .from = held_drops }, Dropped.reached);
    try test_pointer.spinUntil(win, Back.reached);
    try testing.expectEqual(@as(usize, 0), test_rig.records(h, .call, "com.superlogical.terminal.resize", steady_from));

    const downs = test_rig.downs(h);
    try proxy.say("cut data\n");
    try test_pointer.spinUntil(reconnecting, test_rig.PaneSays.reached);
    try proxy.say("restore\n");
    try test_pointer.spinUntil(win, Back.reached);
    try testing.expectEqual(downs, test_rig.downs(h));

    // The host's link dies unseen, then the pane's stream drops: the drop
    // asks the link at once, and the ping finds it dead, not a keepalive
    // period later.
    try proxy.say("orphan control\n");
    try proxy.say("cut data\n");
    try rig.until(.{ .attempted = .{ .host = h, .from = downs } });

    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(win, Back.reached);
    try proxy.say("cut control\n");
    try rig.until(.{ .host_failed = h });
    try rig.until(.{ .attempted = .{ .host = h, .from = test_rig.downs(h) } });
    const waiting = test_rig.downs(h);
    const drops_before_cut = st.drops.load(.monotonic);
    try proxy.say("cut\n");
    try test_pointer.spinUntil(Dropped{ .st = st, .from = drops_before_cut }, Dropped.reached);
    try Held.through(win, term.pane);
    try testing.expectEqual(waiting, test_rig.downs(h));
    try testing.expectEqual(@as(u32, 0), st.tries.load(.monotonic));
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(win, Back.reached);
    try proxy.say("refuse control\n");
    const Refused = struct {
        fn reached(x: *store_mod.Host) bool {
            return x.conn == .down and x.conn.down.reason == .incompatible;
        }
    };
    try test_pointer.spinUntil(h, Refused.reached);
    const refused_at = test_rig.downs(h);
    const dialled = try proxy.dials();
    try proxy.say("refuse\n");
    var words: std.heap.ArenaAllocator = .init(testing.allocator);
    defer words.deinit();
    const refusal = (try hosts.paneNotice(words.allocator(), h, "127.0.0.1", win.start.state, false, true, false)).?;
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = term.pane.block, .words = refusal.name }, test_rig.PaneSays.reached);
    try expectNotice(win.tabs.frames.values()[0], refusal);
    try test_pointer.spinUntil(term.pane, Held.reached);
    try Held.through(win, term.pane);
    try pressRetry(win, h);
    try rig.until(.{ .attempted = .{ .host = h, .from = refused_at } });
    try test_pointer.spinUntil(h, Refused.reached);
    try Held.through(win, term.pane);
    try testing.expectEqual(refused_at + 1, test_rig.downs(h));
    const resumed_from = st.resumes.load(.monotonic);
    try proxy.say("restore\n");
    try pressRetry(win, h);
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(win, Back.reached);
    try testing.expectEqual(dialled + 1, try proxy.dials());
    try testing.expectEqual(resumed_from + 1, st.resumes.load(.monotonic));
    try testing.expectEqual(fresh, st.fresh.load(.monotonic));
    try proxy.say("refuse control\n");
    try test_pointer.spinUntil(h, Refused.reached);
    try expectFailed(win, h);
    try proxy.say("restore\n");
    try proxy.say("hold\n");
    try pressRetry(win, h);
    try test_pointer.spinUntil(h, Trying.reached);
    try expectDialling(win, h);
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    try expectDialling(win, h);
    try rig.until(.{ .host_failed = h });
    try expectFailed(win, h);
    try rig.until(.{ .attempted = .{ .host = h, .from = test_rig.downs(h) } });
    try expectFailed(win, h);
    try proxy.say("restore\n");
    Window.woke(win, true);
    try testing.expect(Trying.reached(h));
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(win, Back.reached);

    try other.call("session.own_block", .{ .session_id = sid, .block_ids = &[_]api.BlockId{block}, .mode = "take" });
    try other.call("com.superlogical.terminal.resize", .{ .session_id = sid, .block_id = block, .args = .{ .columns = 30, .rows = 8, .cell_width_px = 8, .cell_height_px = 16 } });
    const frame = win.tabs.frames.get(block).?;
    try test_pointer.spinUntil(frame, pane_test.Sized.shown);
    const grid = term.grid;
    const front = c.gtk_window_new().?;
    defer c.gtk_window_destroy(@ptrCast(front));
    c.gtk_window_present(@ptrCast(front));
    try rig.until(.{ .inactive = win });
    const posted = desktop_notification.posted;
    try other.call("com.superlogical.terminal.write", .{ .session_id = sid, .block_id = block, .args = .{ .data = "\x1b]7501;state=blocked\x07\n" } });
    try test_pointer.spinUntil(posted + 1, notified);
    const withdrawn = desktop_notification.withdrawn;
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    try testing.expectEqual(withdrawn, desktop_notification.withdrawn);
    const anew_from = rig.store.now();
    h.pausing = true;
    h.link.pause();
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try testing.expect(!h.link.resumed);
    try test_pointer.spinUntil(win, Back.reached);
    try other.call("session.disown_block", .{ .session_id = sid, .block_ids = &[_]api.BlockId{block} });
    try test_pointer.spinUntil(pane_test.Owns{ .h = h, .s = sid, .b = block }, pane_test.Owns.reached);
    try expectSize(other, sid, block, grid);
    try test_pointer.spinUntil(frame, pane_test.Sized.gone);
    try testing.expectEqual(@as(usize, 1), test_rig.records(h, .call, "com.superlogical.terminal.resize", anew_from));
    try testing.expectEqual(@as(usize, 1), test_rig.records(h, .call, "com.superlogical.terminal.set_theme", anew_from));
    var line: [256]u8 = undefined;
    try testing.expect(try test_rig.logHas(try std.fmt.bufPrint(&line, " resize block={f} cols={d} rows={d} cell_w={d} cell_h={d} frame_w={d} frame_h={d} owner=other sent=true why=client\n", .{ block, grid[0], grid[1], grid[2], grid[3], term.fb_w, term.fb_h })));
    try testing.expectEqual(withdrawn, desktop_notification.withdrawn);
}

fn notified(want: usize) bool {
    return desktop_notification.posted == want;
}

test "a cut ends every wait still owed rex's answer, telling nothing: Move into Current Tab, Autobalance's split, a new tab, Insert Path, an action, Move Pane to New Tab, Go to Directory, a download and Preview File stop waiting, a paste typed ahead of the new tab goes nowhere, and the person hears of the pane act, the tab and the action; a tab cut off after rex moved it to the shown session is whole there once the link is back, and what had moved into the shown tab is evened then, once, while a shown tab the move wasn't for keeps the split another client made in it meanwhile; a pane clicked while the link was down closes once it is back, and the pane left has the keyboard, as one pane does after a cut during Move to Session or Close Pane; a key while the link is down counts as typed nowhere, Close pressed while the link is down closes nothing, and on a No tabs page the window" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const proxy = try Proxy.start("cut_proxy.py", &.{try env("NOM_GUI_TEST_REX2")});
    defer proxy.helper.stop();
    var address: [64]u8 = undefined;
    const h = try addHost(rig, "cut", try std.fmt.bufPrint(&address, "127.0.0.1:{d}", .{proxy.port}));
    try rig.until(.{ .host_up = h });
    const from = try rig.sessionOn(h, "cut-from");
    const joining = (try showOpen(win, h, from)).pane.block;
    const joining_tab = h.view(from).?.windowOf(joining).?.window_id.?;
    const sid = try rig.sessionOn(h, "cut-test");
    const block = (try showOpen(win, h, sid)).pane.block;
    _ = try rig.startKeyboard();
    try rig.until(.{ .active = win });

    win.run(.{ .action = .tab_new });
    const NewTab = struct {
        win: *Window,
        first: api.BlockId,
        fn reached(s: @This()) bool {
            const t = only(s.win) orelse return false;
            return !t.pane.block.eql(s.first) and t.drawn > 0;
        }
    };
    try test_pointer.spinUntil(NewTab{ .win = win, .first = block }, NewTab.reached);
    const shown = only(win).?;
    const run_dir = std.mem.span(os.getenv("XDG_RUNTIME_DIR") orelse return error.TestNoRuntimeDir);
    var path_buf: [512]u8 = undefined;
    const held_file = try std.fmt.bufPrint(&path_buf, "{s}/nom-held.bin", .{run_dir});
    win.run(.{ .action = .split_down });
    const Split = struct {
        fn reached(w: *Window) bool {
            return w.tabs.frames.count() == 2 and w.waiting(.owing) == 0;
        }
    };
    try test_pointer.spinUntil(win, Split.reached);
    var line_buf: [600]u8 = undefined;
    _ = h.blockCall("com.superlogical.terminal.write", shown.pane.session, shown.pane.block, .{ .data = try std.fmt.bufPrint(&line_buf, "clear; echo {s}/nom-\"\"held.bin\r", .{run_dir}) }, .none);
    try test_rig.waitScreen(shown, "/nom-held.bin ");
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const other = try Rig.openClient(try env("NOM_GUI_TEST_REX2"));
    defer other.close();
    const filling = win.tabs.window.?;
    try proxy.say("hold\n");
    try popover_test.pickFromRow(rig, pointer, .{ .kind = .tab, .id = joining_tab.uuid }, "Move into Current Tab");
    win.into.?.moved_at = h.view(sid).?.revision;
    _ = h.callWith("session.new_split", .{ .session_id = sid, .anchor_id = shown.pane.block, .direction = "horizontal", .side = "after", .ratio = 0.3, .layout = .{ .block = .{ .flavor = api.shell_flavor } } }, .none);
    try transfer_test.ctrlClickOn(try rig.startKeyboard(), pointer, shown, held_file);
    const Asked = struct {
        fn reached(w: *Window) bool {
            return w.downloads.items.len == 1;
        }
    };
    try test_pointer.spinUntil(win, Asked.reached);
    win.run(.{ .action = .quick_look });
    win.run(.{ .action = .quick_look });
    try testing.expectEqual(@as(usize, 1), win.waiting(.preview));
    win.run(.{ .action = .split_right });
    win.run(.{ .action = .insert_path });
    try rig.until(.{ .inactive = win });
    win.run(.{ .action = .move_to_new_tab });
    win.run(.{ .action = .go_to_directory });
    win.run(.{ .action = .tab_new });
    const typed_from = rig.store.now();
    win.run(.{ .action = .paste });
    try testing.expect(win.ahead.waits());
    win.runNamed("nomheld", .{}, null, "palette");
    try testing.expect(win.into != null);
    try testing.expect(win.folder.?.owner != null and win.palette.open);
    try testing.expect(win.away != null);
    try testing.expectEqual(@as(usize, 1), win.waiting(.download));
    try testing.expectEqual(@as(usize, 1), win.waiting(.owing));
    try testing.expect(win.follow != null);
    try testing.expect(win.insert_path.?.asked != null);
    try testing.expectEqual(@as(usize, 1), win.waiting(.action));
    const TabHolds = struct {
        h: *store_mod.Host,
        s: api.SessionId,
        tab: api.WindowId,
        panes: usize,
        fn reached(t: @This()) bool {
            const w = (t.h.view(t.s) orelse return false).window(t.tab) orelse return false;
            return w.blockCount() == t.panes;
        }
    };
    try test_pointer.spinUntil(popover_test.BlockIn{ .h = other.host(), .session = sid, .block = joining, .tab = joining_tab }, popover_test.BlockIn.reached);
    try test_pointer.spinUntil(TabHolds{ .h = other.host(), .s = sid, .tab = filling, .panes = 4 }, TabHolds.reached);
    const log = @import("../log.zig");
    for (0..log.default_per_second) |_| log.line(.nom, std.log.Level.warn.asText(), "", .{});
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    try testing.expect(win.into == null);
    try testing.expect(win.folder == null and !win.palette.open);
    try testing.expect(win.away == null);
    try testing.expectEqual(@as(usize, 0), win.downloads.items.len);
    try testing.expect(win.follow == null);
    try testing.expect(!win.ahead.waits());
    try testing.expectEqual(@as(usize, 0), test_rig.records(h, .call, "block.event", typed_from));
    try testing.expect(win.insert_path.?.asked == null);
    try testing.expectEqual(win.waiting(.insert_path), win.waits.count());
    for ([_]@import("../desk/failure.zig").Act{ .pane, .tab_new, .preview }) |act| try testing.expect(test_rig.toastOf(win, .{ .call_failed = act }) == null);
    try testing.expect(test_rig.toastOf(win, .{ .download_failed = 1 }) == null);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expect(test_rig.toastOf(win, (try @import("../desk/notice.zig").failed(arena.allocator(), "cut-test", "nomheld", "")).key) == null);
    try testing.expect(win.insert_path.?.listing == null);
    for ([_][]const u8{ "session.transfer_window", "session.new_split", "session.new_window", "com.superlogical.terminal.list_dir", "com.superlogical.terminal.download_begin" }) |method| {
        var said_buf: [256]u8 = undefined;
        const said = try std.fmt.bufPrint(&said_buf, "host:cut warning msg=\"{s} got no answer because the connection was lost. The server may or may not have performed it.\"", .{method});
        try testing.expect(try test_rig.logHas(said));
    }
    const restored_from = rig.store.now();
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(popover_test.BlockIn{ .h = h, .session = sid, .block = joining, .tab = joining_tab }, popover_test.BlockIn.reached);
    try pane_test.Splits.wait(rig, 4, &.{ 0.5, 2.0 / 3.0, 0.5 });
    try testing.expectEqual(@as(usize, 1), test_rig.records(h, .call, "session.resize_pane", restored_from));

    try rig.keyboard().press("escape");
    try rig.until(.{ .active = win });
    const beside = h.view(sid).?.windowOf(block).?.window_id.?;
    const late = (try showOpen(win, h, try rig.sessionOn(h, "cut-late"))).pane;
    const late_session = late.session;
    const late_block = late.block;
    const late_tab = h.view(late.session).?.windowOf(late.block).?.window_id.?;
    try pane_test.selectTab(rig, sid, filling);
    try test_pointer.spinUntil(popover_test.ShownOn{ .win = win, .h = h, .s = sid, .tab = filling }, popover_test.ShownOn.reached);
    const Joined = struct {
        h: *store_mod.Host,
        s: api.SessionId,
        fn reached(j: @This()) bool {
            return std.meta.eql(j.h.joined, j.s);
        }
    };
    try test_pointer.spinUntil(Joined{ .h = h, .s = sid }, Joined.reached);
    try proxy.say("hold\n");
    try popover_test.pickFromRow(rig, pointer, popover_test.tabKey(late_tab), "Move into Current Tab");
    win.into.?.moved_at = h.view(sid).?.revision;
    try pane_test.selectTab(rig, sid, beside);
    try test_pointer.spinUntil(popover_test.ShownOn{ .win = win, .h = h, .s = sid, .tab = beside }, popover_test.ShownOn.reached);
    try testing.expect(win.place.watched.?.eql(beside));
    try test_pointer.spinUntil(popover_test.BlockIn{ .h = other.host(), .session = sid, .block = late_block, .tab = late_tab }, popover_test.BlockIn.reached);
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    try testing.expect(win.place.owes(filling));
    try pane_test.splitAs(other, sid, block, "horizontal", 0.3);
    const again_from = rig.store.now();
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try pane_test.Splits.wait(rig, 2, &.{0.3});
    try testing.expectEqual(@as(usize, 0), test_rig.records(h, .call, "session.resize_pane", again_from));
    try testing.expect(test_rig.toastOf(win, .evened) == null);

    const kept = win.tabs.focused.?;
    const clicked = for (win.tabs.terms()) |f| {
        if (!f.block.eql(kept)) break f;
    } else return error.TestNoPane;
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    var watch: keys_test.Watch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    try watch.press(rig.keyboard(), "ctrl+shift+w");
    try testing.expectEqual(@as(c.guint, 0), win.close_source);
    try pointer.click(clicked.term.?.area);
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(Joined{ .h = h, .s = sid }, Joined.reached);
    try rig.keyboard().press("ctrl+shift+w");
    try test_pointer.spinUntil(pane_test.Panes{ .win = win, .n = 1 }, pane_test.Panes.shown);
    try rig.keyboard().typeText("left");
    try rig.until(.{ .drawn_has = .{ .term = win.tabs.frames.get(kept).?.term.?, .needle = "left" } });

    const moving: popover_test.BlockIn = .{ .h = h, .session = late_session, .block = kept, .tab = beside };
    try proxy.say("hold\n");
    try popover_test.moveToSession(rig, pointer, beside, "cut-late");
    try test_pointer.spinUntil(popover_test.BlockIn{ .h = other.host(), .session = late_session, .block = kept, .tab = beside }, popover_test.BlockIn.reached);
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    try testing.expectEqual(kept, win.tabs.focused.?);
    try testing.expect(paneHoldsKeyboard(win));
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(moving, popover_test.BlockIn.reached);
    try test_pointer.spinUntil(popover_test.ShownOn{ .win = win, .h = h, .s = sid, .tab = filling }, popover_test.ShownOn.reached);
    try popover_test.keepsTyping(rig, h, .{ .session = sid, .tab = filling, .block = win.tabs.focused.? }, "moved");

    const closed = win.tabs.focused.?;
    const panes = win.tabs.frames.count();
    try proxy.say("hold\n");
    try rig.keyboard().press("ctrl+shift+w");
    try test_pointer.spinUntil(popover_test.PaneGone{ .rig = other, .b = .{ .session = sid, .tab = filling, .block = closed } }, popover_test.PaneGone.reached);
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    const typed = h.typed;
    try watch.press(rig.keyboard(), "a");
    try testing.expectEqualDeep(typed, h.typed);
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(pane_test.Panes{ .win = win, .n = panes - 1 }, pane_test.Panes.shown);
    try testing.expect(!win.tabs.focused.?.eql(closed));
    try popover_test.keepsTyping(rig, h, .{ .session = sid, .tab = filling, .block = win.tabs.focused.? }, "shut");

    const emptied = (try showOpen(win, h, try rig.sessionOn(h, "cut-empty"))).pane;
    try other.call("session.close_window", .{ .session_id = emptied.session, .window_id = h.view(emptied.session).?.windowOf(emptied.block).?.window_id.? });
    try test_pointer.spinUntil(win.empty, test_rig.laid);
    try proxy.say("cut\n");
    try rig.until(.{ .host_down = h });
    try test_pointer.spinUntil(win.status, test_rig.laid);
    try watch.press(rig.keyboard(), "ctrl+shift+w");
    try testing.expectEqual(@as(c.guint, 0), win.close_source);
    try proxy.say("restore\n");
    try rig.until(.{ .host_up = h });
    try test_pointer.spinUntil(win.empty, test_rig.laid);
    try rig.keyboard().press("ctrl+shift+w");
    try test_pointer.spinUntil(rig, Rig.windowGone);
}

fn only(w: *Window) ?*@import("terminal_widget.zig").TerminalWidget {
    const frames = w.tabs.frames.values();
    if (frames.len != 1) return null;
    return frames[0].term;
}

fn showOpen(win: *Window, h: *store_mod.Host, sid: api.SessionId) !*@import("terminal_widget.zig").TerminalWidget {
    win.showSession(h, sid);
    const Open = struct {
        win: *Window,
        host: *store_mod.Host,
        sid: api.SessionId,
        fn reached(s: @This()) bool {
            if (!s.win.place.isShown(s.host.key, s.sid)) return false;
            const t = only(s.win) orelse return false;
            return t.pane.session.eql(s.sid) and t.drawn > 0 and t.pane.stats.stream_open.load(.monotonic);
        }
    };
    try test_pointer.spinUntil(Open{ .win = win, .host = h, .sid = sid }, Open.reached);
    return only(win).?;
}

fn expectSize(other: *Rig, sid: api.SessionId, block: api.BlockId, grid: [4]u16) !void {
    var buf: [96]u8 = undefined;
    const want = try std.fmt.bufPrint(&buf, "{{\"columns\":{d},\"rows\":{d},\"cell_width_px\":{d},\"cell_height_px\":{d},", .{ grid[0], grid[1], grid[2], grid[3] });
    const has = try other.answerHas("com.superlogical.terminal.size", .{ .session_id = sid, .block_id = block }, want);
    if (!has) std.debug.print("rex's terminal.size doesn't hold {s}\n", .{want});
    try testing.expect(has);
}

fn expectNotice(frame: anytype, want: hosts.Notice) !void {
    const box = frame.pill.box.?;
    var texts: [2][]const u8 = undefined;
    var n: usize = 0;
    test_rig.labelsOf(box, &texts, &n);
    try testing.expectEqual(@as(usize, 1), n);
    try testing.expectEqualStrings(want.name, texts[0]);
    try testing.expect(c.gtk_widget_has_css_class(c.gtk_widget_get_first_child(box).?, "nom-pill-name") != 0);
    const tooltip = want.tooltip orelse return testing.expectEqual(@as(?[]const u8, null), frame.pill.tipText());
    try testing.expectEqualStrings(tooltip, frame.pill.tipText() orelse "");
    const wrap = frame.wrap.?;
    try test_rig.framesPainted(wrap);
    const rect = try test_rig.boundsIn(box, wrap);
    var picked = c.gtk_widget_pick(wrap, rect.origin.x + rect.size.width / 2, rect.origin.y + rect.size.height / 2, c.GTK_PICK_DEFAULT);
    while (picked) |p| : (picked = c.gtk_widget_get_parent(p)) if (p == box) break;
    try testing.expect(picked == box);
}

test "with no server on this computer the window offers Start Rex Server, on its page and in its row's popover in the page's words, runs it only on a press, says why it failed, then waits for it with no Start on the page or in the popover, and offers it again when the redial after its start goes down; given --rex it never offers" {
    const rig = try Rig.openWith("", .{ .rex = "unix:///nonexistent/nom-test/server.sock" });
    defer rig.close();
    const win = rig.win.?;
    const own = rig.host();
    try rig.until(.{ .host_down = own });
    try testing.expectEqual(rex_host.DownReason.refused, own.conn.down.reason);
    try rig.until(.{ .host_failed = own });

    win.refresh();
    try testing.expectEqualStrings("status", std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(win.stack)).?));
    try testing.expect(c.gtk_widget_get_visible(win.status_start) == 0);
    try testing.expect(c.gtk_widget_get_visible(win.status_retry) != 0);
    try testing.expect(win.start.state == .given);
    try testing.expectEqualStrings(hosts.no_server_title, std.mem.span(c.adw_status_page_get_title(@ptrCast(win.status)).?));
    win.run(.{ .action = .config_reload });
    try testing.expectEqualStrings("This Computer is not connected.", test_rig.toastOf(win, .config_reload).?.body);

    win.start.state = .idle;
    const failing = [_]?[*:0]const u8{ "sh", "-c", "echo 'no rex here' >&2; exit 3", null };
    win.start_argv = &failing;
    win.refresh();
    try testing.expectEqualStrings(hosts.no_server_body, std.mem.span(c.adw_status_page_get_description(@ptrCast(win.status)).?));
    try testing.expect(c.gtk_widget_get_visible(win.status_start) != 0);
    try testing.expect(win.start.state == .idle);

    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const offer = try openTrouble(win, pointer, own);
    var texts: [5][]const u8 = undefined;
    var n: usize = 0;
    test_rig.labelsOf(offer, &texts, &n);
    try testing.expectEqual(@as(usize, 3), n);
    try testing.expectEqualStrings(hosts.no_server_title, texts[0]);
    try testing.expectEqualStrings(hosts.no_server_body, texts[1]);
    try testing.expectEqualStrings(hosts.start_label, texts[2]);
    const Start = struct {
        win: *Window,
        state: std.meta.Tag(hosts.Start),
        is: bool,
        fn reached(s: @This()) bool {
            return (std.meta.activeTag(s.win.start.state) == s.state) == s.is;
        }
    };
    try clickButton(pointer, test_rig.find(offer, .{ .class = "suggested-action" }).?);
    try test_pointer.spinUntil(Start{ .win = win, .state = .failed, .is = true }, Start.reached);
    const said = std.mem.span(c.adw_status_page_get_description(@ptrCast(win.status)).?);
    try testing.expect(std.mem.indexOf(u8, said, "no rex here") != null);
    try testing.expect(std.mem.indexOf(u8, said, "3") != null);
    try testing.expect(c.gtk_widget_get_visible(win.status_start) != 0);

    var gate_buf: [256]u8 = undefined;
    const gate = try std.fmt.bufPrintSentinel(&gate_buf, "{s}/nom-start-gate", .{std.mem.span(os.getenv("XDG_RUNTIME_DIR") orelse return error.TestNoRuntimeDir)}, 0);
    var script_buf: [320]u8 = undefined;
    const starting = [_]?[*:0]const u8{ "sh", "-c", try std.fmt.bufPrintSentinel(&script_buf, "for i in $(seq 500); do rm {s} 2>/dev/null && exit 0; sleep 0.02; done; exit 1", .{gate}, 0), null };
    win.start_argv = &starting;
    const from = test_rig.downs(own);
    try clickButton(pointer, win.status_start);
    errdefer if (std.Io.Dir.cwd().createFile(os.io(), gate, .{})) |opened| opened.close(os.io()) else |_| {};
    try test_pointer.spinUntil(Start{ .win = win, .state = .running, .is = true }, Start.reached);
    const waits = try openTrouble(win, pointer, own);
    n = 0;
    test_rig.labelsOf(waits, &texts, &n);
    try testing.expectEqual(@as(usize, 2), n);
    win.popovers.close(.ask);
    (try std.Io.Dir.cwd().createFile(os.io(), gate, .{})).close(os.io());
    test_pointer.spinUntil(Start{ .win = win, .state = .waiting, .is = true }, Start.reached) catch |err| {
        std.debug.print("start state {t}: {s}\n", .{ std.meta.activeTag(win.start.state), win.start.saidText() });
        return err;
    };
    try testing.expectEqualStrings(hosts.no_server_waiting, std.mem.span(c.adw_status_page_get_description(@ptrCast(win.status)).?));
    try testing.expect(c.gtk_widget_get_visible(win.status_start) == 0);
    try testing.expect(Trying.reached(own));
    try rig.until(.{ .attempted = .{ .host = own, .from = from } });
    try test_pointer.spinUntil(Start{ .win = win, .state = .waiting, .is = false }, Start.reached);
    try testing.expectEqualStrings(hosts.no_server_body, std.mem.span(c.adw_status_page_get_description(@ptrCast(win.status)).?));
    try testing.expect(c.gtk_widget_get_visible(win.status_start) != 0);
}

test "a rename rex refuses shows The name could not be changed. over rex's reason; a focus that races a close shows nothing" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const first = try rig.newSession();
    const h = rig.host();
    win.run(.{ .action = .session_rename });
    const long: [129:0]u8 = @splat('x');
    test_rig.enterText(win, &long);
    const t = try rig.expectToast(.{ .call_failed = .rename }, "The name could not be changed.", "input: validating: label must be at most 128 characters");
    win.toasts.dismiss(t.key);

    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = first.pane.block, .is = false }, test_rig.Focus.reached);
    const Refused = struct {
        h: *store_mod.Host,
        from: u64,
        fn reached(s: @This()) bool {
            return test_rig.records(s.h, .failed, "session.focus_block", s.from) > 0;
        }
    };
    const from = rig.store.now();
    _ = h.callWith("block.close", .{ .session_id = first.pane.session, .block_id = first.pane.block }, .none);
    first.calls.pressed(first.calls.ctx, first);
    try test_pointer.spinUntil(Refused{ .h = h, .from = from }, Refused.reached);
    for (win.toasts.queue.items.items) |held| try testing.expect(held.key != .call_failed);

    // Host two's Rename Session box is open over the own host's tab, rex
    // drops host two and puts it back before the name is typed: the name
    // goes to no host, neither the own host nor the one put back.
    const h2 = try rig.second();
    const s2 = try rig.sessionOn(h2, "nom-two");
    win.run(.{ .action = .session_rename, .on = .{ .host = h2, .session = s2 } });
    const back = try rig.dropAndPutBack(h2);
    const typed_at = rig.store.now();
    test_rig.enterText(win, "renamed");
    try testing.expectEqual(@as(usize, 0), rig.sent("session.set_label", typed_at));
    try testing.expectEqual(@as(usize, 0), test_rig.records(back, .call, "session.set_label", typed_at));
}

fn prefsHold(win: *Window, id: []const u8) bool {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const got = prefs.load(arena.allocator(), win.prefs_save.path orelse return false).prefs;
    for (got.disconnected) |held| if (std.mem.eql(u8, held, id)) return true;
    return false;
}

const PrefsHold = struct {
    win: *Window,
    id: []const u8,
    held: bool,
    fn reached(s: @This()) bool {
        return prefsHold(s.win, s.id) == s.held;
    }
};

test "Disconnect Host… rests a host without dialling until Connect Host…: its sessions leave the sidebar, a group counts it, prefs keep it, a real press on the group lists it dimmed, each quick press after it folding or listing it again, the notification its program posted goes with it, and its row's menu connects it" {
    const rig = try Rig.open("");
    defer rig.close();
    _ = try rig.newSession();
    const win = rig.win.?;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const h = try rig.second();
    const id = try testing.allocator.dupe(u8, h.listed_id);
    defer testing.allocator.free(id);
    try rig.until(.saved);
    try testing.expect(!prefsHold(win, id));
    win.run(.{ .action = .host_disconnect, .host = "nobody" });
    try testing.expect(test_rig.upAndSynced(h));

    const sid = try rig.sessionOn(h, "rest-test");
    try rig.showDrawn(h, sid);
    const block = rig.findPane(sid, null, false).?.pane.block;
    const posted = desktop_notification.posted;
    _ = h.blockCall("com.superlogical.terminal.write", sid, block, .{ .data = "printf '\\033]7501;state=blocked\\007'\r" }, .none);
    try test_pointer.spinUntil(posted + 1, notified);
    const withdrawn = desktop_notification.withdrawn;
    win.run(.{ .action = .host_disconnect, .host = "two" });
    try testing.expectEqual(withdrawn + 1, desktop_notification.withdrawn);
    try testing.expect(h.conn == .paused and h.sessions.items.len == 0);
    win.refresh();
    try testing.expect(rows.find(win.listed, rows.hostKey(h)) == null);
    try test_pointer.spinUntil(h, Rests.reached);
    try test_pointer.spinUntil(PrefsHold{ .win = win, .id = id, .held = true }, PrefsHold.reached);
    const ups = h.link.line.stats.ups.load(.monotonic);
    var turns: usize = 0;
    while (turns < 200) : (turns += 1) _ = c.g_main_context_iteration(null, 0);
    try testing.expect(h.conn == .paused and h.link.line.stats.ups.load(.monotonic) == ups);

    const group = win.sidebar.cells.get(rows.host_group_key).?;
    const Opened = struct {
        fn reached(w: *Window) bool {
            return w.paused_open;
        }
    };
    try pointer.click(group.row);
    try test_pointer.spinUntil(win, Opened.reached);
    win.refresh();
    try testing.expect(c.gtk_widget_has_css_class(win.sidebar.cells.get(rows.hostKey(h)).?.row, "nom-row-stale") != 0);
    try pointer.hover(group.row);
    try test_rig.quickClicks(pointer, 1);
    try testing.expect(!win.paused_open);
    try test_rig.quickClicks(pointer, 1);
    try testing.expect(win.paused_open);

    try popover_test.pickFromRow(rig, pointer, rows.hostKey(h), "Connect Host…");
    try rig.until(.{ .host_up = h });
    win.refresh();
    try testing.expect(rows.find(win.listed, rows.host_group_key) == null);
    try testing.expect(rows.find(win.listed, rows.hostKey(h)) != null);
    try test_pointer.spinUntil(PrefsHold{ .win = win, .id = id, .held = false }, PrefsHold.reached);
}

const HostsBody = struct {
    host: *store_mod.Host,
    needle: []const u8,
    fn reached(s: @This()) bool {
        return std.mem.indexOf(u8, s.host.hosts_body, s.needle) != null;
    }
};

test "Edit Host… saves a host's name, address and icon on the server and keeps what nom doesn't know of it; Save is greyed while a check fails" {
    const rig = try Rig.open("");
    defer rig.close();
    const win = rig.win.?;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    const h = try rig.second();
    const own = rig.host();
    const two = try env("NOM_GUI_TEST_REX2");
    _ = own.callWith("hosts.put", .{ .host = .{ .id = h.listed_id, .label = "two", .endpoints = .{two}, .x_nom_test = .{ .n = 1 } } }, .none);
    try test_pointer.spinUntil(HostsBody{ .host = own, .needle = "x_nom_test" }, HostsBody.reached);

    const sid = try rig.sessionOn(h, "edit-test");
    _ = try showOpen(win, h, sid);
    errdefer _ = own.callWith("hosts.put", .{ .host = .{ .id = h.listed_id, .label = "two", .endpoints = .{two} } }, .none);

    win.run(.{ .action = .host_edit, .host = "two" });
    const dialog = win.edit.?;
    const name: *c.GtkEditable = @ptrCast(dialog.name);
    c.gtk_editable_set_text(name, "two ");
    try testing.expect(c.gtk_widget_is_sensitive(dialog.save) == 0 and dialog.checked().problem() != null);
    c.gtk_editable_set_text(name, "");
    try testing.expect(c.gtk_widget_is_sensitive(dialog.save) == 0);
    c.gtk_editable_set_text(name, "two-b");
    c.gtk_editable_set_text(@ptrCast(dialog.url), "me@two");
    try testing.expect(c.gtk_widget_is_sensitive(dialog.save) == 0);
    c.gtk_editable_set_text(@ptrCast(dialog.url), two);
    try testing.expect(c.gtk_widget_is_sensitive(dialog.save) != 0 and dialog.checked().problem() == null);
    const block = win.tabs.frames.keys()[0];
    const row_key = rows.hostKey(h);
    const ups = h.link.line.stats.ups.load(.monotonic);
    c.adw_combo_row_set_selected(@ptrCast(dialog.icon), 3);
    try pointer.click(dialog.save);
    try test_pointer.spinUntil(HostsBody{ .host = own, .needle = "server.rack" }, HostsBody.reached);
    try testing.expect(std.mem.indexOf(u8, own.hosts_body, "x_nom_test") != null);
    try testing.expect(win.edit == null);
    const Shown = struct {
        fn reached(x: *store_mod.Host) bool {
            return std.mem.eql(u8, x.icon, "server.rack");
        }
    };
    try test_pointer.spinUntil(h, Shown.reached);
    try rig.until(.{ .host_named = "two-b" });
    try testing.expect(rig.hostNamed("two-b").? == h and rig.hostNamed("two") == null);
    try testing.expectEqual(ups, h.link.line.stats.ups.load(.monotonic));
    try testing.expect(test_rig.upAndSynced(h));
    try testing.expect(win.tabs.frames.count() == 1 and win.tabs.frames.keys()[0].eql(block));
    try testing.expect(only(win).?.pane.stats.stream_open.load(.monotonic));
    win.refresh();
    try testing.expectEqualStrings("two-b", rows.find(win.listed, row_key).?.title);
    try testing.expect(win.place.isShown(h.key, sid) and win.shownHost().? == h);
    _ = own.callWith("hosts.put", .{ .host = .{ .id = h.listed_id, .label = "two", .endpoints = .{two} } }, .none);
    try rig.until(.{ .host_named = "two" });
}

fn rowNamed(self: *settings_hosts.Page, id: []const u8) ?settings_hosts.Row {
    for (self.rows.items, 0..) |candidate, i| {
        if (std.mem.eql(u8, candidate.id, id)) return self.rowAt(i);
    }
    return null;
}

const RowReads = struct {
    page: *settings_hosts.Page,
    id: []const u8,
    subtitle: []const u8,

    fn reached(r: RowReads) bool {
        const row = rowNamed(r.page, r.id) orelse return false;
        return std.mem.eql(u8, std.mem.span(c.adw_action_row_get_subtitle(@ptrCast(row.widget))), r.subtitle);
    }
};

const agent_secret = "nomsecretword";
const stub_key_comment = "nom-stub-key-comment";

const StubAsk = struct { argv: []const []const u8, agent: []const u8, pid: std.os.linux.pid_t };

fn agentsAsked(a: std.mem.Allocator) ![]const StubAsk {
    var path_buf: [512]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "{s}/ssh-add.log", .{try env("XDG_RUNTIME_DIR")});
    const text = std.Io.Dir.cwd().readFileAlloc(os.io(), path, a, .limited(1 << 16)) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    var asks: std.ArrayList(StubAsk) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| try asks.append(a, try std.json.parseFromSliceLeaky(StubAsk, a, line, .{}));
    return asks.items;
}

const SlowChecks = struct {
    running: usize,

    fn reached(x: @This()) bool {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var stubs: usize = 0;
        for (agentsAsked(a) catch return false) |ask| stubs += @intFromBool(std.mem.indexOf(u8, procRead(a, "{d}/cmdline", .{ask.pid}) catch "", "ssh-add") != null);
        const descendants = childrenHolding(a, std.os.linux.getpid(), "cmdline", "ssh-add") catch return false;
        return stubs == x.running and (descendants > 0) == (x.running > 0);
    }

    fn wait(x: @This()) !void {
        try test_pointer.spinUntilTimed(x, reached);
    }
};

const Peeked = struct {
    answered: bool = false,
    status: ?u8 = null,
    bytes: usize = 0,

    fn answer(ctx: ?*anyopaque, status: ?u8, peeked: []const u8) void {
        const self: *Peeked = @ptrCast(@alignCast(ctx));
        self.* = .{ .answered = true, .status = status, .bytes = peeked.len };
    }

    fn reached(self: *Peeked) bool {
        return self.answered;
    }
};

fn forgetAgentsAsked() !void {
    var path_buf: [512]u8 = undefined;
    std.Io.Dir.cwd().deleteFile(os.io(), try std.fmt.bufPrint(&path_buf, "{s}/ssh-add.log", .{try env("XDG_RUNTIME_DIR")})) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}

fn removeSessionAgent() !void {
    std.Io.Dir.cwd().deleteFile(os.io(), try env("SSH_AUTH_SOCK")) catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
}

const AgentNote = struct {
    page: *settings_hosts.Page,
    asks: ?usize,
    says: []const u8,

    fn reached(x: @This()) bool {
        var arena = std.heap.ArenaAllocator.init(testing.allocator);
        defer arena.deinit();
        if (x.page.asking != null) return false;
        if (x.asks) |asks| if ((agentsAsked(arena.allocator()) catch return false).len != asks) return false;
        if (x.says.len == 0) return c.gtk_widget_get_visible(x.page.note) == 0;
        return test_rig.says(x.page.note, x.says);
    }

    fn wait(x: @This()) !void {
        try test_pointer.spinUntilTimed(x, reached);
    }
};

fn showSettingsPage(s: *Settings, index: c_int) void {
    c.gtk_list_box_select_row(@ptrCast(@alignCast(s.sidebar)), c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.sidebar)), index));
}

fn showRemoteHostsAgain(s: *Settings) void {
    showSettingsPage(s, 0);
    showSettingsPage(s, 2);
}

fn applyAgentSocket(s: *Settings, path: [*:0]const u8) void {
    const row = s.widgets[fixture.rowOf("ssh.agent_socket")].?;
    c.gtk_editable_set_text(@ptrCast(row), path);
    _ = c.g_signal_emit_by_name(row, "apply");
}

fn expectAgentNote(rig: *Rig, s: *Settings, page: *settings_hosts.Page) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const win = rig.win.?;
    const session_agent = try env("SSH_AUTH_SOCK");
    try testing.expect(std.mem.startsWith(u8, session_agent, try env("XDG_RUNTIME_DIR")));
    try (AgentNote{ .page = page, .asks = 1, .says = "No agent is running." }).wait();

    try test_rig.writeFile(session_agent, "none");
    s.follow();
    try testing.expect(page.asking == null);
    win.commit("remote_control", false);
    try testing.expect(page.asking == null);
    showRemoteHostsAgain(s);
    try (AgentNote{ .page = page, .asks = 2, .says = "The agent has no keys." }).wait();
    try test_rig.writeFile(session_agent, "keys");
    showRemoteHostsAgain(s);
    try (AgentNote{ .page = page, .asks = 3, .says = "" }).wait();

    showRemoteHostsAgain(s);
    try testing.expect(page.asking != null);
    showSettingsPage(s, 0);
    try testing.expect(page.asking == null);
    try (SlowChecks{ .running = 0 }).wait();
    try forgetAgentsAsked();
    showSettingsPage(s, 2);
    try (AgentNote{ .page = page, .asks = 1, .says = "" }).wait();

    const typed = "~/keys/" ++ agent_secret ++ " $'\".sock";
    const chosen = try std.fmt.allocPrint(a, "{s}/{s}", .{ try env("HOME"), typed[2..] });
    applyAgentSocket(s, typed);
    try (AgentNote{ .page = page, .asks = 2, .says = "No agent at that path." }).wait();
    try testing.expectEqualStrings(chosen, (try agentsAsked(a))[1].agent);
    try std.Io.Dir.cwd().createDirPath(os.io(), std.fs.path.dirname(chosen).?);
    defer std.Io.Dir.cwd().deleteFile(os.io(), chosen) catch {};
    try test_rig.writeFile(chosen, "none");
    showRemoteHostsAgain(s);
    try (AgentNote{ .page = page, .asks = 3, .says = "The agent has no keys." }).wait();
    try test_rig.writeFile(chosen, "keys");
    showRemoteHostsAgain(s);
    try (AgentNote{ .page = page, .asks = 4, .says = "" }).wait();

    applyAgentSocket(s, "~/keys/missing.sock");
    applyAgentSocket(s, "");
    try (AgentNote{ .page = page, .asks = null, .says = "" }).wait();
    const asked = try agentsAsked(a);
    try testing.expectEqualStrings(session_agent, asked[asked.len - 1].agent);

    try forgetAgentsAsked();
    applyAgentSocket(s, typed);
    try (AgentNote{ .page = page, .asks = 1, .says = "" }).wait();
    try testing.expect(!try test_rig.logHas(agent_secret));
    try testing.expectEqual(@as(usize, 0), try filesHolding(stub_key_comment));
    for (win.toasts.queue.items.items) |toast| for ([_][]const u8{ agent_secret, stub_key_comment }) |word| {
        try testing.expect(std.mem.indexOf(u8, toast.title, word) == null);
        try testing.expect(std.mem.indexOf(u8, toast.body, word) == null);
    };
    var drawn: [4096][]const u8 = undefined;
    var labels: usize = 0;
    test_rig.labelsOf(s.window, &drawn, &labels);
    test_rig.labelsOf(win.window, &drawn, &labels);
    try testing.expect(labels < drawn.len);
    for (drawn[0..labels]) |text| try testing.expect(std.mem.indexOf(u8, text, stub_key_comment) == null);
    win.run(.{ .action = .debug_copy });
    var report_buf: [8192]u8 = undefined;
    const report = try pane_test.clipboardText(win, &report_buf);
    try testing.expect(report.len < report_buf.len);
    try testing.expect(std.mem.indexOf(u8, report, "nom") != null);
    try testing.expect(std.mem.indexOf(u8, report, agent_secret) == null);
    try testing.expect(std.mem.indexOf(u8, report, stub_key_comment) == null);
    try test_rig.writeFile(session_agent, "none");
    applyAgentSocket(s, "");
    try (AgentNote{ .page = page, .asks = 2, .says = "The agent has no keys." }).wait();
    try test_rig.writeFile(session_agent, "refuses");
    showRemoteHostsAgain(s);
    try (AgentNote{ .page = page, .asks = 3, .says = "" }).wait();

    try test_rig.writeFile(session_agent, "keys");
    const cancel = c.g_cancellable_new().?;
    defer g.unref(cancel);
    var peeked: Peeked = .{};
    const peek: proc.Peek = .{ .on_exit = hosts.empty_agent_exit, .bytes = hosts.empty_agent_says.len + 1 };
    try testing.expect(proc.runStoppable(&hosts.agentCheck(try a.dupeSentinel(u8, session_agent, 0)), cancel, peek, &Peeked.answer, &peeked));
    try test_pointer.spinUntil(&peeked, Peeked.reached);
    try testing.expectEqual(@as(?u8, 0), peeked.status);
    try testing.expectEqual(@as(usize, 0), peeked.bytes);

    try test_rig.writeFile(session_agent, "slow");
    showRemoteHostsAgain(s);
    try (SlowChecks{ .running = 1 }).wait();
    showSettingsPage(s, 0);
    try (SlowChecks{ .running = 0 }).wait();

    showSettingsPage(s, 2);
    for (0..10) |_| showRemoteHostsAgain(s);
    try (SlowChecks{ .running = 1 }).wait();
    showSettingsPage(s, 0);
    try (SlowChecks{ .running = 0 }).wait();

    showSettingsPage(s, 2);
    try (SlowChecks{ .running = 1 }).wait();
    c.gtk_window_close(@ptrCast(s.window));
    try (SlowChecks{ .running = 0 }).wait();
}

const Typed = struct {
    row: *c.GtkWidget,
    needle: []const u8,
    fn reached(x: @This()) bool {
        return std.mem.indexOf(u8, std.mem.span(c.gtk_editable_get_text(@ptrCast(x.row))), x.needle) != null;
    }
};

test "Settings › Remote Hosts lists the hosts in the sidebar's order with each one's state, a first connection with no Retry; Retry dials at once, Connect resumes a host that was disconnected, the (i) opens Edit Host, Add Remote Host… and Forward Port… open sheets on the Settings window, and dragging a handle onto another row reorders the sidebar's hosts, kept in prefs; the note under SSH agent socket is asked of ssh-add only when the page shows or the path changes, and neither the path nor a key reaches nom.log, a toast or Copy Debug Info; a check still running when the page is left, flipped away from or closed with Settings is stopped" {
    const rig = try Rig.openWith("", .{ .keyboard = true });
    defer rig.close();
    const win = rig.win.?;
    const two = try rig.second();
    _ = rig.host().callWith("hosts.put", .{ .host = .{ .label = "aaa", .endpoints = .{"127.0.0.1:1"} } }, .none);
    try rig.until(.{ .host_named = "aaa" });
    const aaa = rig.hostNamed("aaa").?;
    try rig.until(.{ .host_failed = aaa });
    var listed = try Listed.init(aaa);
    defer listed.remove(rig);
    defer win.store.setHostOrder(&.{}) catch {};
    try forgetAgentsAsked();
    try removeSessionAgent();
    defer removeSessionAgent() catch {};
    defer forgetAgentsAsked() catch {};

    win.run(.{ .action = .settings });
    const s = win.settings.?;
    const page = s.hosts_page.?;
    const settings_window = s.window;
    _ = c.g_object_ref(settings_window);
    defer g.unref(settings_window);
    win.refresh();
    try testing.expect(page.asking == null);
    showSettingsPage(s, 2);
    try testing.expectEqualStrings("remote_hosts", std.mem.span(c.gtk_stack_get_visible_child_name(@ptrCast(@alignCast(s.stack))).?));
    const pointer = try test_pointer.Pointer.start(s.window);
    defer pointer.stop();

    var ra = rowNamed(page, aaa.listed_id).?;
    var rt = rowNamed(page, two.listed_id).?;
    try testing.expect(ra.index < rt.index);
    try testing.expect(test_rig.find(ra.widget, .{ .button = "Retry" }) != null and test_rig.find(rt.widget, .{ .button = "Retry" }) == null);
    const said = std.mem.span(c.adw_action_row_get_subtitle(@ptrCast(ra.widget)));
    try testing.expect(std.mem.startsWith(u8, said, "127.0.0.1:1") and std.mem.indexOf(u8, said, "Couldn\u{2019}t connect") != null);
    try testing.expect(std.mem.indexOf(u8, std.mem.span(c.adw_action_row_get_subtitle(@ptrCast(rt.widget))), "Couldn\u{2019}t connect") == null);

    const from = test_rig.downs(aaa);
    try clickButton(pointer, test_rig.find(ra.widget, .{ .button = "Retry" }).?);
    try test_pointer.spinUntil(RowReads{ .page = page, .id = aaa.listed_id, .subtitle = "127.0.0.1:1 \u{b7} Connecting\u{2026}" }, RowReads.reached);
    ra = rowNamed(page, aaa.listed_id).?;
    try testing.expect(test_rig.find(ra.widget, .{ .class = "nom-host-trying" }) != null);
    try testing.expect(test_rig.find(ra.widget, .{ .button = "Retry" }) == null);
    try rig.until(.{ .attempted = .{ .host = aaa, .from = from } });
    try rig.until(.{ .host_failed = aaa });
    rt = rowNamed(page, two.listed_id).?;

    try clickButton(pointer, test_rig.find(rt.widget, .{ .class = "circular" }).?);
    const Editing = struct {
        fn reached(w: *Window) bool {
            return w.edit != null;
        }
    };
    try test_pointer.spinUntil(win, Editing.reached);
    try testing.expect(win.editing.? == two.handle);
    win.edit.?.close();

    try test_pointer.spinUntil(s.window, test_rig.windowActive);
    c.gtk_widget_set_visible(win.window, 0);
    var sheet = try openSheet(win, pointer, page.add);
    try testing.expect(c.gtk_widget_get_visible(win.window) == 0);
    try testing.expect(!win.palette.open);
    try testing.expectEqualStrings("Add Remote Host", std.mem.span(c.adw_dialog_get_title(@ptrCast(sheet))));
    var url = win.edit.?.url;
    var add = test_rig.find(sheet, .{ .button = "Add" }).?;
    try testing.expect(c.gtk_widget_is_sensitive(add) == 0);
    try testing.expect(test_rig.says(sheet, hosts.address_hint));
    try testing.expect(test_rig.says(sheet, "Rex connects to the address and saves it on this computer."));
    try testing.expect(test_rig.find(sheet, .{ .button = "Remove Host\u{2026}" }) == null);
    c.gtk_editable_set_text(@ptrCast(url), "ssh://me:x@nowhere.invalid");
    try testing.expect(c.gtk_widget_is_sensitive(add) == 0);
    try testing.expect(test_rig.says(sheet, "An ssh:// address can\u{2019}t carry a password."));
    try testing.expect(!test_rig.says(sheet, hosts.address_hint));
    const keyboard = rig.keyboard();
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = url, .flag = c.GTK_STATE_FLAG_FOCUS_WITHIN }, test_pointer.Flag.reached);
    try keyboard.press("enter");
    try keyboard.typeText("x");
    try test_pointer.spinUntil(Typed{ .row = url, .needle = "x" }, Typed.reached);
    try testing.expect(c.gtk_widget_has_css_class(add, "keyboard-activating") == 0);
    try testing.expect(test_rig.dialogShown(win));
    try testing.expectEqual(@as(usize, 0), win.added.items.items.len);
    try keyboard.press("escape");
    try test_pointer.spinUntil(win, test_rig.sheetGone);

    _ = try openSheet(win, pointer, page.add);
    url = win.edit.?.url;
    add = win.edit.?.save;
    c.gtk_editable_set_text(@ptrCast(url), "127.0.0.2:2");
    c.gtk_editable_set_text(@ptrCast(win.edit.?.name), "added");
    c.adw_combo_row_set_selected(@ptrCast(win.edit.?.icon), 3);
    try clickButton(pointer, add);
    try test_pointer.spinUntil(win, test_rig.sheetGone);
    try rig.until(.{ .host_named = "added" });
    var added = try Listed.init(rig.hostNamed("added").?);
    defer added.remove(rig);
    try testing.expect(std.mem.indexOf(u8, rig.host().hosts_body, "server.rack") != null);
    added.remove(rig);

    _ = try openSheet(win, pointer, page.add);
    url = win.edit.?.url;
    c.gtk_editable_set_text(@ptrCast(url), "127.0.0.3:3");
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = url, .flag = c.GTK_STATE_FLAG_FOCUS_WITHIN }, test_pointer.Flag.reached);
    try keyboard.press("enter");
    try test_pointer.spinUntil(win, test_rig.sheetGone);
    try rig.until(.{ .host_named = "127.0.0.3" });
    var unnamed = try Listed.init(rig.hostNamed("127.0.0.3").?);
    unnamed.remove(rig);
    win.refresh();

    sheet = try openSheet(win, pointer, page.forward_port);
    try testing.expect(c.gtk_widget_get_visible(win.window) == 0);
    try testing.expectEqualStrings("Forward Port", std.mem.span(c.adw_dialog_get_title(@ptrCast(sheet))));
    try testing.expect(test_rig.says(sheet, "Open a session on This Computer to add a forward."));
    c.gtk_editable_set_text(@ptrCast(page.sheet.?.port), "8080");
    try testing.expect(c.gtk_widget_is_sensitive(test_rig.find(sheet, .{ .button = "Forward" }).?) == 0);
    try clickButton(pointer, test_rig.find(sheet, .{ .button = "Cancel" }).?);
    try test_pointer.spinUntil(win, test_rig.sheetGone);
    try testing.expect(page.sheet == null);

    win.run(.{ .action = .host_disconnect, .host = "two" });
    rt = rowNamed(page, two.listed_id).?;
    try testing.expect(test_rig.find(rt.widget, .{ .button = "Connect" }) != null and two.conn == .paused);
    try clickButton(pointer, test_rig.find(rt.widget, .{ .button = "Connect" }).?);
    try rig.until(.{ .host_up = two });
    try testing.expect(test_rig.find(rowNamed(page, two.listed_id).?.widget, .{ .button = "Connect" }) == null);

    ra = rowNamed(page, aaa.listed_id).?;
    rt = rowNamed(page, two.listed_id).?;
    const handle = test_rig.find(rt.widget, .{ .class = "dim-label" }).?;
    try pointer.hover(handle);
    try pointer.press();
    const tick = c.gtk_widget_add_tick_callback(s.window, @ptrCast(&test_pointer.keepTicking), null, null);
    defer c.gtk_widget_remove_tick_callback(s.window, tick);
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = handle, .flag = c.GTK_STATE_FLAG_ACTIVE }, test_pointer.Flag.reached);
    try test_pointer.spinUntil(handle, test_pointer.dragArmed);
    try pointer.moveTo(handle, 40, 4);
    try test_pointer.spinUntil(handle, test_pointer.dragging);
    try pointer.moveTo(ra.widget, 60, 6);
    try pointer.moveTo(ra.widget, 60, 4);
    test_pointer.spinUntil(popover_test.RowMarked{ .row = ra.widget, .class = "nom-drop-target" }, popover_test.RowMarked.reached) catch |err| {
        try pointer.release();
        return err;
    };
    test_pointer.spinUntil(handle, test_pointer.movable) catch |err| {
        try pointer.release();
        return err;
    };
    try pointer.release();
    const Ordered = struct {
        page: *settings_hosts.Page,
        first: []const u8,
        fn reached(o: @This()) bool {
            return o.page.win.store.host_order.items.items.len == 2 and rowNamed(o.page, o.first).?.index == 0;
        }
    };
    try test_pointer.spinUntil(Ordered{ .page = page, .first = two.listed_id }, Ordered.reached);
    try testing.expect(c.gtk_widget_has_css_class(ra.widget, "nom-drop-target") == 0);
    try testing.expectEqualStrings(aaa.listed_id, win.store.host_order.items.items[1]);
    try testing.expect(win.store.hosts.items[0] == rig.host() and win.store.hosts.items[1] == two and win.store.hosts.items[2] == aaa);
    try testing.expect(win.sidebar.cells.get(rows.hostKey(aaa)) == null);
    try win.store.been_up.load(win.store.alloc, &.{aaa.listed_id});
    win.refresh();
    try testing.expect(c.gtk_list_box_row_get_index(@ptrCast(win.sidebar.cells.get(rows.hostKey(two)).?.row)) < c.gtk_list_box_row_get_index(@ptrCast(win.sidebar.cells.get(rows.hostKey(aaa)).?.row)));
    const Kept = struct {
        win: *Window,
        two: []const u8,
        fn reached(x: @This()) bool {
            var arena = std.heap.ArenaAllocator.init(testing.allocator);
            defer arena.deinit();
            const got = prefs.load(arena.allocator(), x.win.prefs_save.path orelse return false).prefs.host_order;
            return got.len == 2 and std.mem.eql(u8, got[0], x.two);
        }
    };
    try test_pointer.spinUntil(Kept{ .win = win, .two = two.listed_id }, Kept.reached);
    try expectAgentNote(rig, s, page);
}

const OwnRex = struct {
    restore: bool,
    env_arg: [:0]u8,
    script: [:0]u8,
    sock: [:0]u8,
    start: [5:null]?[*:0]const u8 = undefined,

    fn begin(self: *OwnRex) !void {
        const first = std.mem.span(os.getenv("NOM_GUI_TEST_REX") orelse return error.TestNoRex);
        const prefix = "unix://";
        const path = if (std.mem.startsWith(u8, first, prefix)) first[prefix.len..] else first;
        const root = std.fs.path.dirname(std.fs.path.dirname(path) orelse return error.TestNoRoot) orelse return error.TestNoRoot;
        const helpers = std.mem.span(os.getenv("NOM_GUI_TEST_HELPERS") orelse return error.TestNoHelpers);
        self.env_arg = try std.fmt.allocPrintSentinel(testing.allocator, "NOM_REX_ROOT={s}-own", .{root}, 0);
        self.script = try std.fmt.allocPrintSentinel(testing.allocator, "{s}/../../tools/throwaway_rex.sh", .{helpers}, 0);
        self.sock = try std.fmt.allocPrintSentinel(testing.allocator, "unix://{s}-own/run/rex.sock", .{root}, 0);
        self.start = .{ "env", self.env_arg.ptr, "sh", self.script.ptr, "start" };
        self.restore = false;
    }

    fn end(self: OwnRex) void {
        testing.allocator.free(self.env_arg);
        testing.allocator.free(self.script);
        testing.allocator.free(self.sock);
    }

    fn run(self: *OwnRex, verb: [:0]const u8) bool {
        const restore = if (self.restore) "NOM_REX_RESTORE=true" else "NOM_REX_RESTORE=false";
        const argv = [_:null]?[*:0]const u8{ "env", self.env_arg.ptr, restore, "sh", self.script.ptr, verb.ptr, null };
        var err: ?*c.GError = null;
        const ok = c.g_spawn_sync(null, @ptrCast(@constCast(&argv)), null, c.G_SPAWN_SEARCH_PATH | c.G_SPAWN_STDOUT_TO_DEV_NULL | c.G_SPAWN_STDERR_TO_DEV_NULL, null, null, null, null, null, &err) != 0;
        if (err) |held| c.g_error_free(held);
        return ok;
    }
};

test "a plugin's pane back from its server's restart while the plugin can't run keeps its last screen under Not running, is asked neither size nor theme while it can't, and both once the plugin runs" {
    var own: OwnRex = undefined;
    try own.begin();
    defer own.end();
    own.restore = true;
    if (!own.run("start")) return error.TestOwnRexNotStarted;
    defer _ = own.run("stop");
    const rig = try Rig.openWith("", .{ .rex = own.sock });
    defer rig.close();
    const win = rig.win.?;
    const host = rig.host();
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const init_lua = try test_rig.initLuaOf(rig, arena.allocator());
    const module = try std.fs.path.join(arena.allocator(), &.{ std.fs.path.dirname(init_lua).?, "clock.lua" });
    try test_rig.writeFile(module, test_rig.clockModule("12:04"));
    try test_rig.writeFile(init_lua, test_rig.clock_plugin);
    defer test_rig.writeFile(init_lua, "") catch {};
    _ = host.callWith("server.config_reload", api.NoArgs{}, .none);
    try test_pointer.spinUntil(test_rig.PluginRuns{ .host = host }, test_rig.PluginRuns.reached);
    _ = host.callWith("session.create", .{ .label = "clocks", .initial_windows = .{.{ .layout = .{ .block = .{ .flavor = "example.clock.clock" } } }} }, .none);
    try rig.until(.{ .session_named = .{ .host = host, .name = "clocks" } });
    const sid = for (host.sessions.items) |s| {
        if (std.mem.eql(u8, s.label, "clocks")) break s.id;
    } else unreachable;
    try rig.showDrawn(host, sid);
    const block = win.tabs.focused.?;
    const term = rig.findPane(sid, block, false).?;
    try test_rig.waitScreen(term, "12:04");
    try test_pointer.spinUntil(test_rig.RexSized{ .term = term }, test_rig.RexSized.reached);
    try testing.expect(rig.sent("example.clock.resize", 0) > 0);
    try testing.expect(rig.sent("example.clock.set_theme", 0) > 0);

    try test_rig.writeFile(module, test_rig.broken_clock);
    if (!own.run("stop")) return error.TestOwnRexNotStopped;
    try rig.until(.{ .host_down = host });
    const from = rig.store.now();
    if (!own.run("start")) return error.TestOwnRexNotStarted;
    try rig.until(.{ .host_up = host });
    try test_pointer.spinUntil(test_rig.PaneSays{ .win = win, .block = block, .words = "Not running" }, test_rig.PaneSays.reached);
    try testing.expectEqual(@as(usize, 1), test_rig.count(term, "12:04"));
    try testing.expectEqual(@as(usize, 0), rig.sent("example.clock.resize", from));
    try testing.expectEqual(@as(usize, 0), rig.sent("example.clock.set_theme", from));

    try test_rig.writeFile(module, test_rig.clockModule("12:05"));
    _ = host.callWith("server.config_reload", api.NoArgs{}, .none);
    try test_rig.waitScreen(term, "12:05");
    try test_pointer.spinUntil(test_rig.RexSized{ .term = term }, test_rig.RexSized.reached);
    try testing.expect(rig.sent("example.clock.set_theme", from) > 0);
}

test "with no server yet, This Computer's popover offering Start closes once one started elsewhere is up; Stop Server… asks, then stops the server nom shows; Restart Server… stops it and starts one again, a new process, which nom dials; a failed start's words go once the own server is up" {
    var own: OwnRex = undefined;
    try own.begin();
    defer own.end();
    defer _ = own.run("stop");
    const rig = try Rig.openWith("", .{ .rex = own.sock });
    defer rig.close();
    const win = rig.win.?;
    const host = rig.host();
    win.start.state = .idle;
    try rig.until(.{ .host_down = host });
    {
        const row_pointer = try test_pointer.Pointer.start(win.window);
        defer row_pointer.stop();
        _ = try openTrouble(win, row_pointer, host);
        if (!own.run("start")) return error.TestOwnRexNotStarted;
        try rig.until(.{ .host_up = host });
        try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });
    }
    win.start.state = .given;

    win.run(.{ .action = .settings });
    const s = win.settings.?;
    const server = s.server_page.?;
    c.gtk_list_box_select_row(@ptrCast(@alignCast(s.sidebar)), c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(s.sidebar)), 1));
    const pointer = try test_pointer.Pointer.start(s.window);
    defer pointer.stop();

    const asked_from = rig.store.now();
    _ = try openSheet(win, pointer, server.stop);
    try testing.expectEqual(@as(usize, 0), rig.sent("server.stop", asked_from));
    try testing.expectEqualStrings("Stop the Rex Server?", std.mem.span(c.adw_alert_dialog_get_heading(@ptrCast(test_rig.visibleDialog(win).?))));
    _ = c.adw_dialog_close(test_rig.visibleDialog(win).?);
    var turns: usize = 0;
    while (turns < 100) : (turns += 1) _ = c.g_main_context_iteration(null, 0);
    try testing.expect(host.isUp() and !win.restarting);

    _ = try openSheet(win, pointer, server.stop);
    try clickButton(pointer, test_rig.find(@ptrCast(test_rig.visibleDialog(win).?), .{ .button = "Stop Server" }).?);
    try rig.until(.{ .host_down = host });
    try testing.expect(!win.restarting);
    win.refresh();
    const hosts_page = s.hosts_page.?;
    try testing.expect(c.gtk_widget_is_sensitive(hosts_page.add) == 0);
    try testing.expect(c.gtk_widget_is_sensitive(hosts_page.forward_port) == 0);
    win.start.state = .{ .failed = "exit 3: no rex here" };

    if (!own.run("start")) return error.TestOwnRexNotStarted;
    try rig.until(.{ .host_up = host });
    const second_instance = try testing.allocator.dupe(u8, host.instance.id);
    defer testing.allocator.free(second_instance);
    try testing.expect(win.start.state == .idle);
    win.start_argv = &own.start;
    win.refresh();
    _ = try openSheet(win, pointer, server.restart);
    try testing.expectEqualStrings("Restart the Rex Server?", std.mem.span(c.adw_alert_dialog_get_heading(@ptrCast(test_rig.visibleDialog(win).?))));
    try clickButton(pointer, test_rig.find(@ptrCast(test_rig.visibleDialog(win).?), .{ .button = "Restart Server" }).?);
    try rig.until(.{ .host_down = host });
    const Back = struct {
        id: []const u8,
        h: *store_mod.Host,
        fn reached(x: @This()) bool {
            return test_rig.upAndSynced(x.h) and !std.mem.eql(u8, x.id, x.h.instance.id);
        }
    };
    try test_pointer.spinUntil(Back{ .id = second_instance, .h = host }, Back.reached);
    try testing.expect(!win.restarting);
}
