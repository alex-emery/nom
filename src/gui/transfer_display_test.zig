//! The transfer window tests on the launcher's throwaway rex: the sidebar lists a block rex detaches until its row places it again, and nom's own forward and not another client's, and Close Forward stops only nom's; a ctrl+click on a localhost link in a remote pane forwards and opens it, or refuses a port rex refuses, and on a host file's path downloads it; a terminal refuses a pasted folder and shows a pasted file's upload, a file browser copies dropped and pasted files and folders, by path here and as a tar to another host, and a row dragged out of one goes to the pane beside it; a file chooser's answer is read as a drop is, a pane's Uploads button lists what was uploaded to it, and Copy Block ID copies the focused block's id.
const std = @import("std");
const linux = std.os.linux;
const g = @import("gobject.zig");
const c = g.c;
const test_pointer = @import("test_pointer.zig");
const test_keyboard = @import("test_keyboard.zig");
const pane_test = @import("pane_display_test.zig");
const test_rig = @import("test_rig.zig");
const Rig = test_rig.Rig;
const Opened = test_rig.Opened;
const TerminalWidget = @import("terminal_widget.zig").TerminalWidget;
const os = @import("../os.zig");
const test_log = @import("../test_log.zig");
const api = @import("../rex/api.zig");
const store_mod = @import("../desk/store.zig");
const TabKey = @import("../desk/status.zig").TabKey;
const forward = @import("../rex/forward.zig");
const forwards = @import("../desk/forwards.zig");
const hosts = @import("../desk/hosts.zig");
const desk_toasts = @import("../desk/toasts.zig");
const Window = @import("window.zig").Window;
const upload_paste = @import("upload_paste.zig");
const palette = @import("palette.zig");
const pane_header = @import("pane_header.zig");
const KeyWatch = @import("keys_display_test.zig").Watch;
const colourOf = @import("toast_display_test.zig").colourOf;

const testing = std.testing;

/// Another client's forward on the rig's rex: a `rex forward new` of the
/// test's own, as the CLI or Rex.app would run one.
fn foreignForward(session: api.SessionId) !linux.pid_t {
    var rex_buf: [4096]u8 = undefined;
    const rex = forward.Forwards.rexPath(&rex_buf) orelse return error.TestNoRexCommand;
    var server_buf: [600]u8 = undefined;
    const server = try std.fmt.bufPrintSentinel(&server_buf, "--server={s}", .{std.mem.span(os.getenv("NOM_GUI_TEST_REX") orelse return error.TestNoRex)}, 0);
    var session_buf: [64]u8 = undefined;
    const session_arg = try std.fmt.bufPrintSentinel(&session_buf, "--session={f}", .{session}, 0);
    const argv = [_:null]?[*:0]const u8{ rex, server, "--autostart=false", "--color=never", "forward", "new", "-L", "0:127.0.0.1:9", session_arg };
    return (try os.spawn(rex, &argv, .{ .nowhere, .nowhere, .nowhere }, std.c.environ)).pid;
}

/// The session's tunnel blocks whose tunnel.info has answered, once the
/// server's clients are known: what the rows decide from.
const Tunnels = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    want: usize,
    found: [4]api.BlockId = undefined,
    n: usize = 0,

    fn reached(self: *Tunnels) bool {
        if (!self.h.clients_known) return false;
        self.n = 0;
        for (self.h.listedBlocks(self.s)) |b| {
            const id = b.block_id orelse continue;
            if (b.kind() != .tunnel) continue;
            const f = self.h.factsOf(id) orelse return false;
            if (f.tunnel == null) return false;
            if (self.n < self.found.len) self.found[self.n] = id;
            self.n += 1;
        }
        return self.n == self.want;
    }

    fn has(self: *const Tunnels, b: api.BlockId) bool {
        for (self.h.listedBlocks(self.s)) |lb| if (lb.block_id) |id| if (id.eql(b)) return true;
        return false;
    }
};

fn forwardRows(win: *Window) usize {
    win.refresh();
    var n: usize = 0;
    for (win.listed.rows) |row| {
        if (row.key.kind == .forward) n += 1;
    }
    return n;
}

const PortsHeld = struct {
    h: *store_mod.Host,
    b: api.BlockId,
    needle: []const u8,
    fn reached(self: @This()) bool {
        const f = self.h.factsOf(self.b) orelse return false;
        return std.mem.indexOf(u8, f.ports, self.needle) != null;
    }
};

fn portRow(win: *Window, title: []const u8) ?palette.Item {
    for (win.palette.shown) |i| if (std.mem.eql(u8, win.palette.items[i].title, title)) return win.palette.items[i];
    return null;
}

pub fn printedPort(term: *TerminalWidget, before: []const u8) !u16 {
    try test_rig.waitScreen(term, before);
    var buf: [64 * 1024]u8 = undefined;
    const text = test_rig.screenText(term, &buf);
    const at = std.mem.indexOf(u8, text, before).? + before.len;
    return std.fmt.parseInt(u16, text[at .. std.mem.indexOfScalarPos(u8, text, at, ';') orelse return error.TestNotOnScreen], 10);
}

const OwnGone = struct {
    win: *Window,
    tunnels: *const Tunnels,
    block: api.BlockId,
    fn reached(self: @This()) bool {
        return self.win.fwd.children.items.len == 0 and !self.tunnels.has(self.block);
    }
};

pub const Windows = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    want: usize,
    pub fn reached(self: @This()) bool {
        const v = self.h.view(self.s) orelse return false;
        return v.windowList().len == self.want;
    }
};

pub fn rowAt(list: *c.GtkWidget, index: usize) ?*c.GtkWidget {
    const row = c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(list)), @intCast(index)) orelse return null;
    return @ptrCast(row);
}

test "the sidebar lists a block rex detaches until its row places it again, and nom's own forward and not another client's; Forward Port lists no port of This Computer's; Close Forward stops nom's and leaves the other's alone" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    const win = rig.win.?;
    const h = rig.host();
    const s = term.pane.session;

    // A block rex detaches is listed under its session, and once its row
    // places it again it is listed no more: rex says each with
    // session_view_changed, the view gaining or losing it. A new
    // split's block and a floating one in a window that isn't active are
    // in the view. The row follows the view by a list's answer: the settled
    // state is what a detach and a place want.
    const first = term.pane.block;
    const first_tab = h.view(s).?.windowOf(first).?.window_id.?;
    rig.write(term, "python3 -I -m http.server --bind 127.0.0.1 0\r");
    win.run(.{ .action = .tab_new });
    try test_pointer.spinUntil(Windows{ .h = h, .s = s, .want = 2 }, Windows.reached);
    const parked = blk: {
        for (h.view(s).?.windowList()) |*w| for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (!id.eql(first)) break :blk id;
        return error.TestNoSecondBlock;
    };
    // Each leg acts, then waits until the list holds the leg's block, no
    // list ask is still out to change it, and the view and the rows the
    // window drew agree with the leg: a new block is the one the list or
    // the view holds that `known` doesn't.
    const Act = enum { split, float, detach, place };
    const Leg = struct { act: Act, in_view: bool = true, makes_block: bool = false };
    const legs = [_]Leg{
        .{ .act = .split, .makes_block = true },
        .{ .act = .float, .makes_block = true },
        .{ .act = .detach, .in_view = false },
        .{ .act = .place },
    };
    const Watch = struct {
        win: *Window,
        h: *store_mod.Host,
        s: api.SessionId,
        leg: Leg,
        known: []const api.BlockId,
        block: ?api.BlockId,

        fn reached(self: *@This()) bool {
            if (self.block == null) self.block = self.fresh();
            const b = self.block orelse return false;
            const listed = (Tunnels{ .h = self.h, .s = self.s, .want = 0 }).has(b);
            const asking = self.h.asking(.list_blocks, self.s) != null;
            const in_view = self.h.view(self.s).?.windowOf(b) != null;
            return listed and !asking and in_view == self.leg.in_view and self.drawn(b) != self.leg.in_view;
        }

        fn drawn(self: *const @This(), b: api.BlockId) bool {
            for (self.win.listed.rows) |row| if (row.key.kind == .detached and std.mem.eql(u8, &row.key.id, &b.uuid)) return true;
            return false;
        }

        fn fresh(self: *const @This()) ?api.BlockId {
            for (self.h.listedBlocks(self.s)) |lb| if (lb.block_id) |id| if (!self.isKnown(id)) return id;
            for (self.h.view(self.s).?.windowList()) |*w| for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (!self.isKnown(id)) return id;
            return null;
        }

        fn isKnown(self: *const @This(), id: api.BlockId) bool {
            for (self.known) |k| if (k.eql(id)) return true;
            return false;
        }
    };
    var known: [4]api.BlockId = .{ first, parked, undefined, undefined };
    var n: usize = 2;
    for (legs, 0..) |leg, i| {
        errdefer std.debug.print("detached leg {d}: {any}\n", .{ i, leg });
        switch (leg.act) {
            .split => win.run(.{ .action = .split_right }),
            .float => if (h.callWith("session.new_layer", .{ .session_id = s, .window_id = first_tab, .bounds = [4]f64{ 0.5, 0.5, 0.4, 0.4 }, .layout = .{ .block = .{ .flavor = api.shell_flavor } } }, .none) == null) return error.TestNotSent,
            .detach => if (h.callWith("session.detach_block", .{ .session_id = s, .block_id = parked }, .none) == null) return error.TestNotSent,
            .place => _ = win.sidebar.calls.event(win.sidebar.calls.ctx, .{ .activate = .{ .kind = .detached, .id = parked.uuid } }),
        }
        var watch: Watch = .{ .win = win, .h = h, .s = s, .leg = leg, .known = known[0..n], .block = if (leg.makes_block) null else parked };
        try test_pointer.spinUntil(&watch, Watch.reached);
        if (leg.makes_block) {
            known[n] = watch.block.?;
            n += 1;
        }
    }
    try testing.expect(!h.view(s).?.window(first_tab).?.layerOf(known[3]).?.isTiled());
    try testing.expect(!h.view(s).?.active_window_id.?.eql(first_tab));

    const foreign = try foreignForward(s);
    defer {
        _ = linux.kill(foreign, .TERM);
        var status: i32 = 0;
        _ = linux.waitpid(foreign, &status, 0);
    }
    var tunnels: Tunnels = .{ .h = h, .s = s, .want = 1 };
    try test_pointer.spinUntil(&tunnels, Tunnels.reached);
    const theirs = tunnels.found[0];
    try testing.expectEqual(@as(usize, 0), forwardRows(win));

    try test_pointer.spinUntil(PortsHeld{ .h = h, .b = first, .needle = "\"port\":" }, PortsHeld.reached);
    win.run(.{ .action = .forward_port });
    try testing.expect(win.palette.open);
    try testing.expectEqualStrings("Type a port on This Computer, such as 8080", std.mem.span(c.gtk_entry_get_placeholder_text(@ptrCast(win.palette.entry))));
    try testing.expectEqual(@as(usize, 0), win.palette.shown.len);
    // Where rex is refused port 9 here, below 1024, a free port follows.
    test_rig.enterText(win, "9");
    try rig.until(.{ .listening = win });
    const pid = win.fwd.children.items[0].pid;
    const shown = test_rig.toastOf(win, .{ .forward = pid }) orelse return error.TestNoForwardingToast;
    try testing.expectEqualStrings("Forwarding localhost:9", shown.title);
    var link_buf: [64]u8 = undefined;
    const link = try std.fmt.bufPrint(&link_buf, "http://localhost:{d} opens on this computer.", .{win.fwd.children.items[0].port.?});
    try testing.expect(std.mem.startsWith(u8, shown.body, link));
    tunnels.want = 2;
    try test_pointer.spinUntil(&tunnels, Tunnels.reached);
    try testing.expectEqual(@as(usize, 1), forwardRows(win));
    const mine = for (win.listed.rows) |row| {
        if (row.key.kind == .forward) break row;
    } else unreachable;
    try testing.expectEqualStrings("forward", mine.dim);
    try testing.expect(!std.mem.eql(u8, &mine.key.id, &theirs.uuid));

    win.run(.{ .action = .settings });
    const settings_window = win.settings.?;
    const page = settings_window.hosts_page.?;
    c.gtk_list_box_select_row(@ptrCast(@alignCast(settings_window.sidebar)), c.gtk_list_box_get_row_at_index(@ptrCast(@alignCast(settings_window.sidebar)), 2));
    try testing.expect(c.gtk_widget_get_visible(page.list) == 0);
    try testing.expect(c.gtk_widget_get_visible(page.forwards) != 0);
    try testing.expectEqual(@as(usize, 1), page.targets.items.len);
    try testing.expect(page.targets.items[0].block.block.eql(.{ .uuid = mine.key.id }));
    try testing.expect(std.mem.indexOf(u8, std.mem.span(c.adw_action_row_get_subtitle(@ptrCast(rowAt(page.forwards, 0).?))), "This Computer") != null);

    // A stale pick on the other client's forward closes nothing.
    win.closeForward(.{ .host = h.handle, .session = s, .block = theirs });
    // Close Forward on nom's own row stops its child, which closes its block;
    // the sidebar's row asks, and the page's button, which only the Settings
    // window shows, closes without asking.
    _ = win.sidebar.calls.event(win.sidebar.calls.ctx, .{ .activate = mine.key });
    try testing.expect(win.palette.open);
    win.palette.close();
    const pointer = try test_pointer.Pointer.start(settings_window.window);
    defer pointer.stop();
    try pointer.click(test_rig.find(rowAt(page.forwards, 0).?, .{ .type = c.gtk_button_get_type() }).?);
    try test_pointer.spinUntil(OwnGone{ .win = win, .tunnels = &tunnels, .block = .{ .uuid = mine.key.id } }, OwnGone.reached);
    try testing.expectEqual(@as(usize, 0), forwardRows(win));
    try testing.expectEqual(@as(usize, 0), page.targets.items.len);
    try testing.expect(c.gtk_widget_get_visible(page.forwards) == 0);
    // The list that shows nom's block gone was asked after any close of
    // the other's, on the same connection: the other's still stands.
    try testing.expect(tunnels.has(theirs));

    const keyboard = try rig.startKeyboard();
    _ = try test_rig.openSheet(win, pointer, page.forward_port);
    try testing.expect(!win.palette.open);
    var port: *c.GtkWidget = page.sheet.?.port;
    const forward_button = page.sheet.?.forward;
    try testing.expect(c.gtk_widget_is_sensitive(forward_button) == 0);
    c.gtk_editable_set_text(@ptrCast(port), "9");
    try testing.expect(c.gtk_widget_is_sensitive(forward_button) != 0);
    try pointer.click(forward_button);
    try rig.until(.{ .listening = win });
    try test_pointer.spinUntil(win, test_rig.sheetGone);

    _ = try test_rig.openSheet(win, pointer, page.forward_port);
    port = page.sheet.?.port;
    c.gtk_editable_set_text(@ptrCast(port), "9");
    try test_pointer.spinUntil(test_pointer.Flag{ .widget = port, .flag = c.GTK_STATE_FLAG_FOCUS_WITHIN }, test_pointer.Flag.reached);
    try keyboard.press("enter");
    try test_pointer.spinUntil(win, test_rig.sheetGone);
    _ = h.blockCall("com.superlogical.terminal.write", s, first, .{ .data = "\x03" }, .none);
}

fn cellOf(term: *TerminalWidget, needle: []const u8) ![2]usize {
    var buf: [64 * 1024]u8 = undefined;
    const text = test_rig.screenText(term, &buf);
    const at = std.mem.indexOf(u8, text, needle) orelse return error.TestNotOnScreen;
    const line = if (std.mem.lastIndexOfScalar(u8, text[0..at], '\n')) |nl| nl + 1 else 0;
    return .{ at - line + 2, std.mem.count(u8, text[0..at], "\n") };
}

/// A real ctrl+click on the text at the start of `needle` on screen: the
/// pointer rests there, ctrl goes down, and the click waits for the link.
pub fn ctrlClickOn(keyboard: *test_keyboard.Keyboard, pointer: test_pointer.Pointer, term: *TerminalWidget, needle: []const u8) !void {
    const cell = try cellOf(term, needle);
    try pane_test.pointAtCell(pointer, term, cell[0], cell[1]);
    try keyboard.hold("ctrl");
    const Hover = struct {
        fn reached(t: *TerminalWidget) bool {
            return t.hover != null;
        }
    };
    try test_pointer.spinUntil(term, Hover.reached);
    try pointer.press();
    try pointer.release();
    try keyboard.lift("ctrl");
}

pub fn servedDir(buf: []u8) ![:0]const u8 {
    const dir = try std.fmt.bufPrintSentinel(buf, "{s}/nom-served", .{try test_rig.env("XDG_RUNTIME_DIR")}, 0);
    _ = c.g_mkdir_with_parents(dir.ptr, 0o700);
    var file_buf: [600]u8 = undefined;
    const marker_path = try std.fmt.bufPrintSentinel(&file_buf, "{s}/marker.txt", .{dir}, 0);
    if (c.g_file_set_contents(marker_path.ptr, marker, marker.len, null) == 0) return error.TestNotWritten;
    return dir;
}

pub fn serveLinks(buf: []u8, dir: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "cd {s} && python3 -I -c \"import http.server as h, socket as k, threading as t; reserved = k.socket(); reserved.setsockopt(k.SOL_SOCKET, k.SO_REUSEADDR, 1); reserved.bind(('', 0)); s = h.ThreadingHTTPServer(('127.0.0.1', 0), h.SimpleHTTPRequestHandler); o = h.ThreadingHTTPServer(('127.0.0.2', reserved.getsockname()[1]), h.SimpleHTTPRequestHandler); t.Thread(target=o.serve_forever, daemon=True).start(); back = k.socket(); back.setsockopt(k.SOL_SOCKET, k.SO_REUSEADDR, 1); back.bind(('', 0)); q = h.ThreadingHTTPServer(('127.0.0.2', back.getsockname()[1]), h.SimpleHTTPRequestHandler); t.Thread(target=q.serve_forever, daemon=True).start(); idle = k.socket(); idle.bind(('', 0)); unused = idle.getsockname()[1]; idle.close(); print('\\x1b[2J\\x1b[H' + 'http://local' + 'host:%d/marker.txt?t=1' % s.server_address[1] + '\\nhttp://127.0.0' + '.2:%d/marker.txt' % o.server_address[1] + '\\nhttp://local' + 'host:99999/' + '\\nback %d;' % q.server_address[1] + ' idle %d;' % unused, flush=True); s.serve_forever()\" 2>/dev/null\r", .{dir});
}

pub fn linkPort(term: *TerminalWidget, lead: []const u8) !u16 {
    var buf: [64 * 1024]u8 = undefined;
    const text = test_rig.screenText(term, &buf);
    const at = std.mem.indexOf(u8, text, lead) orelse return error.TestNotOnScreen;
    return forward.listenPort(text[at..std.mem.indexOfScalarPos(u8, text, at, '\n').?]) orelse error.TestNoPort;
}

pub fn portListed(other: *Rig, session: api.SessionId, block: api.BlockId, port: u16) !void {
    var held_buf: [32]u8 = undefined;
    const held = try std.fmt.bufPrint(&held_buf, "\"port\":{d},", .{port});
    const listed_by = os.monotonicNs() + 5 * std.time.ns_per_s;
    while (!try other.answerHas("com.superlogical.terminal.ports", .{ .session_id = session, .block_id = block }, held)) if (os.monotonicNs() > listed_by) return error.TestPortNotListed;
}

pub fn signInUrl(buf: []u8, port: u16) ![]const u8 {
    return std.fmt.bufPrint(buf, "https://example.invalid/authorize?redirect_uri=http%3A%2F%2Flocalhost%3A{d}%2Fcb", .{port});
}

pub const Serves = struct {
    port: u16,

    pub fn reached(s: Serves) bool {
        var body: [4096]u8 = undefined;
        return std.mem.endsWith(u8, get(s.port, "/marker.txt", &body) catch return false, marker);
    }
};

/// A plain HTTP GET on this computer's loopback: the response's bytes.
fn get(port: u16, path: []const u8, out: []u8) ![]const u8 {
    const rc = linux.socket(linux.AF.INET, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(rc) != .SUCCESS) return error.TestNoSocket;
    const fd: i32 = @intCast(rc);
    defer os.close(fd);
    const addr: linux.sockaddr.in = .{ .port = std.mem.nativeToBig(u16, port), .addr = std.mem.nativeToBig(u32, 0x7f000001) };
    if (linux.errno(linux.connect(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.in))) != .SUCCESS) return error.TestNotConnected;
    var req_buf: [512]u8 = undefined;
    try os.writeAll(fd, try std.fmt.bufPrint(&req_buf, "GET {s} HTTP/1.0\r\nHost: localhost\r\n\r\n", .{path}));
    var n: usize = 0;
    while (n < out.len) {
        if (!test_log.readyWithin(fd, 2000)) return error.TestNotAnswered;
        const got = try os.read(fd, out[n..]);
        if (got == 0) break;
        n += got;
    }
    return out[0..n];
}

/// A ctrl+click's environment on the launcher's TCP-only rex: the window,
/// its keyboard and pointer, the recorder, and one pane.
const Remote = struct {
    rig: *Rig,
    pointer: test_pointer.Pointer,
    opened: *Opened,
    term: *TerminalWidget,

    fn open() !Remote {
        const rig = try Rig.openWith("", .{ .keyboard = true, .rex = try test_rig.env("NOM_GUI_TEST_REX2") });
        errdefer rig.close();
        try rig.until(.{ .active = rig.win.? });
        const opened = try std.heap.c_allocator.create(Opened);
        opened.* = .{};
        opened.installFiles(rig.win.?);
        const term = try rig.newSession();
        const pointer = try test_pointer.Pointer.start(rig.win.?.window);
        return .{ .rig = rig, .pointer = pointer, .opened = opened, .term = term };
    }

    fn close(self: Remote) void {
        self.pointer.stop();
        self.rig.close();
    }
};

const marker = "nom forwarded this";

const Forwarding = struct {
    win: *Window,
    children: usize,
    failures: usize = 0,

    fn reached(self: @This()) bool {
        var failed: usize = 0;
        for (self.win.toasts.queue.items.items) |t| if (t.key == .forward_failed and t.key.forward_failed != 0) {
            failed += 1;
        };
        return self.win.fwd.children.items.len == self.children and failed == self.failures;
    }
};

pub const SignInTold = struct {
    win: *Window,
    url: []const u8,
    past: ?i32 = null,
    pub fn find(self: @This()) ?desk_toasts.Toast {
        for (self.win.toasts.queue.items.items) |t| if (t.again) |ask| if (t.key.forward_failed != self.past and std.mem.eql(u8, ask.url.?, self.url)) return t;
        return null;
    }
    pub fn reached(self: @This()) bool {
        return self.find() != null;
    }
};

const Spawned = struct {
    win: *Window,
    port: u16,
    fn child(self: @This()) ?*forward.Child {
        for (self.win.fwd.children.items) |*ch| if (ch.listen == self.port and !ch.stopped) return ch;
        return null;
    }
    fn reached(self: @This()) bool {
        return self.child() != null;
    }
};

fn signInFailures(r: Remote, other: *Rig, s: api.SessionId, b: api.BlockId) !void {
    const win = r.rig.win.?;
    const h = r.rig.host();
    const name = hosts.shownName(h);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const loopback = try std.Io.net.IpAddress.parseIp4("127.0.0.2", 0);
    var taken = try loopback.listen(os.io(), .{});
    const taken_port = taken.socket.address.getPort();
    var free = false;
    defer if (!free) taken.deinit(os.io());
    var url_buf: [200]u8 = undefined;
    const url = try signInUrl(&url_buf, taken_port);
    const opened = r.opened.urls.items.len;
    try test_rig.rexOpen(other, h, s, b, .{ .url = url, .forward = .{ .port = taken_port, .host = "127.0.0.2" } });
    var told: SignInTold = .{ .win = win, .url = url };
    try test_pointer.spinUntil(told, SignInTold.reached);
    const first = told.find().?;
    try testing.expectEqualStrings(try std.fmt.allocPrint(a, "A program on {s} asked you to sign in. The sign-in needs port {d} on this computer, but something else is using it. Close that, then try again.", .{ name, taken_port }), first.body);

    told.past = first.key.forward_failed;
    try r.pointer.click((win.toasts.rowOf(first.key) orelse return error.TestNoNotice).buttons[0]);
    try test_pointer.spinUntil(told, SignInTold.reached);
    taken.deinit(os.io());
    free = true;
    try r.pointer.click((win.toasts.rowOf(told.find().?.key) orelse return error.TestNoNotice).buttons[0]);
    try r.opened.wait(opened + 1);
    try testing.expectEqualStrings(url, r.opened.urls.items[opened]);
    const made = (Spawned{ .win = win, .port = taken_port }).child() orelse return error.TestNoChild;
    try testing.expectEqualStrings("127.0.0.2", made.bind);
    try testing.expect(made.sign_in.?.block.?.eql(b));
    try testing.expect(made.open_url == null);

    const path = try a.dupeSentinel(u8, std.mem.span(os.getenv("PATH").?), 0);
    defer _ = c.g_setenv("PATH", path.ptr, 1);
    const dir = try std.fmt.allocPrintSentinel(a, "{s}/nom-fake-rex", .{try test_rig.env("XDG_RUNTIME_DIR")}, 0);
    _ = c.g_mkdir_with_parents(dir.ptr, 0o700);
    _ = c.g_setenv("PATH", dir.ptr, 1);
    var lost_buf: [200]u8 = undefined;
    const lost: SignInTold = .{ .win = win, .url = try signInUrl(&lost_buf, 54546) };
    try test_rig.rexOpen(other, h, s, b, .{ .url = lost.url, .forward = .{ .port = 54546, .host = "localhost" } });
    try test_pointer.spinUntil(lost, SignInTold.reached);
    try testing.expect(win.forwardTyped(h, s, "8080"));
    _ = try r.rig.expectToast(.{ .forward_failed = win.forward_failures }, try std.fmt.allocPrint(a, "Couldn’t forward port 8080 from {s}", .{name}), try std.fmt.allocPrint(a, "nom was making that port reachable from this computer through {s}, but the rex command isn’t on PATH. Choose Forward Port… to try again.", .{name}));
    try testing.expect(lost.find() != null);

    const rex = try std.fmt.allocPrintSentinel(a, "{s}/rex", .{dir}, 0);
    const silent = "#!/bin/sh\ntrap '' TERM\nexec /bin/sleep 600\n";
    if (c.g_file_set_contents(rex.ptr, silent, silent.len, null) == 0) return error.TestNotWritten;
    if (linux.errno(linux.chmod(rex.ptr, 0o700)) != .SUCCESS) return error.TestNotExecutable;
    var stuck: [2]linux.pid_t = @splat(0);
    defer for (stuck) |pid| if (pid != 0) {
        _ = linux.kill(pid, .KILL);
    };
    var waited_buf: [200]u8 = undefined;
    const waited: SignInTold = .{ .win = win, .url = try signInUrl(&waited_buf, 54547) };
    try test_rig.rexOpen(other, h, s, b, .{ .url = waited.url, .forward = .{ .port = 54547, .host = "localhost" } });
    const spawned: Spawned = .{ .win = win, .port = 54547 };
    try test_pointer.spinUntil(spawned, Spawned.reached);
    stuck[0] = spawned.child().?.pid;
    spawned.child().?.started_ms = 0;
    try testing.expect(win.forwardTyped(h, s, "8084"));
    stuck[1] = (Spawned{ .win = win, .port = 8084 }).child().?.pid;
    try test_pointer.spinUntil(waited, SignInTold.reached);
    try testing.expectEqualStrings(try std.fmt.allocPrint(a, "A program on {s} asked you to sign in. nom was connecting this computer to it, but rex didn’t answer within 30 seconds. Try again, or start the sign-in again in its pane.", .{name}), waited.find().?.body);
    try testing.expect(win.fwd.children.items[win.fwd.findPid(stuck[0]) orelse return error.TestNoChild].open_url == null);
    try testing.expect(!try test_rig.logHas("redirect_uri"));
}

test "a ctrl+click on a localhost link in a remote pane forwards its address and opens it there, path and query kept, on the link's own port or a free one when that is taken here; a second click reuses the forward, and Forward Port lists that port as Forwarded and another as not; a typed port that only starts a listed one is forwarded as typed, a listed one picked is forwarded once and its link opens through that forward, and ports that change while the box is open leave the typed text, the caret and the rows; a port rex refuses is refused with its reason; rex open's localhost link opens through it, and its sign-in link opens as written once the redirect's own port is forwarded, fails when that port is taken here, and closes once nothing listens, and one whose listener rex never named stays; a sign-in forward that fails says why with Try Again, which repeats it on its own address as often as it fails and opens the page once it listens, and one with no rex to run or no answer from it says so, a second failure beside it, its link kept by the notice alone and never logged" {
    const r = try Remote.open();
    defer r.close();
    const win = r.rig.win.?;
    var dir_buf: [512]u8 = undefined;
    const dir = try servedDir(&dir_buf);
    var line_buf: [2048]u8 = undefined;
    r.rig.write(r.term, try serveLinks(&line_buf, dir));
    try test_rig.waitScreen(r.term, "http://localhost:");
    const served = try linkPort(r.term, "http://localhost:");

    try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, "http://localhost:");
    try r.opened.wait(1);
    const url = r.opened.urls.items[0];
    const port = forward.listenPort(url).?;
    // The server holds the link's own port here, so the forward is on a free one.
    try testing.expect(port != served);
    try testing.expect(std.mem.endsWith(u8, url, "/marker.txt?t=1"));
    var body: [4096]u8 = undefined;
    const got = try get(port, "/marker.txt?t=1", &body);
    try testing.expect(std.mem.endsWith(u8, got, marker));
    try r.rig.until(.{ .listening = win });
    for (win.toasts.queue.items.items) |t| try testing.expect(t.key != .forward_failed);
    const toast = test_rig.toastOf(win, .{ .forward = win.fwd.children.items[0].pid }) orelse return error.TestNoForwardingToast;
    var title_buf: [64]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&title_buf, "Forwarding localhost:{d}", .{served}), toast.title);

    try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, "http://localhost:");
    try r.opened.wait(2);
    try testing.expectEqualStrings(url, r.opened.urls.items[1]);
    try testing.expectEqual(@as(usize, 1), win.fwd.children.items.len);
    var tunnels: Tunnels = .{ .h = r.rig.host(), .s = r.term.pane.session, .want = 1 };
    try test_pointer.spinUntil(&tunnels, Tunnels.reached);

    const h = r.rig.host();
    var needle_buf: [32]u8 = undefined;
    var title_text: [32]u8 = undefined;
    var beside_text: [32]u8 = undefined;
    const beside = try linkPort(r.term, "http://127.0.0.2:");
    const served_title = try std.fmt.bufPrintSentinel(&title_text, "{d}", .{served}, 0);
    try test_pointer.spinUntil(PortsHeld{ .h = h, .b = r.term.pane.block, .needle = try std.fmt.bufPrint(&needle_buf, "\"port\":{d},", .{served}) }, PortsHeld.reached);
    win.run(.{ .action = .forward_port });
    const served_row = portRow(win, served_title) orelse return error.TestPortNotListed;
    try testing.expect(std.mem.startsWith(u8, served_row.dim, "python"));
    try testing.expectEqualStrings(forwards.forwarded, served_row.chord);
    const beside_row = portRow(win, try std.fmt.bufPrint(&beside_text, "127.0.0.2:{d}", .{beside})) orelse return error.TestPortNotListed;
    try testing.expectEqualStrings("", beside_row.chord);
    test_rig.enterText(win, served_title);
    try testing.expect(!win.palette.open);
    try testing.expectEqual(@as(usize, 1), win.fwd.children.items.len);

    try test_rig.waitScreen(r.term, "http://localhost:99999/");
    try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, "http://localhost:99999/");
    try r.rig.until(.{ .toast = .{ .win = win, .key = .{ .forward_failed = 0 } } });
    try testing.expectEqualStrings(forwards.bad_port, test_rig.toastOf(win, .{ .forward_failed = 0 }).?.body);

    try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, "http://127.0.0.2:");
    try r.opened.wait(3);
    try testing.expectEqual(beside, forward.listenPort(r.opened.urls.items[2]).?);

    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX2"));
    defer other.close();
    const s = r.term.pane.session;
    const b = r.term.pane.block;
    var asked_buf: [200]u8 = undefined;
    const asked = try std.fmt.bufPrint(&asked_buf, "http://localhost:{d}/marker.txt?rex=1", .{served});
    try test_rig.rexOpen(other, r.rig.host(), s, b, .{ .url = asked });
    try r.opened.wait(4);
    try testing.expectEqual(port, forward.listenPort(r.opened.urls.items[3]).?);
    try testing.expect(std.mem.endsWith(u8, r.opened.urls.items[3], "/marker.txt?rex=1"));

    const back = try printedPort(r.term, "back ");
    var auth_buf: [200]u8 = undefined;
    const auth = try signInUrl(&auth_buf, back);
    try portListed(other, s, b, back);
    try test_rig.rexOpen(other, r.rig.host(), s, b, .{ .url = auth, .forward = .{ .port = back, .host = "localhost", .address = "127.0.0.2" } });
    try r.opened.wait(5);
    try testing.expectEqualStrings(auth, r.opened.urls.items[4]);
    const redirected = try get(back, "/marker.txt", &body);
    try testing.expect(std.mem.endsWith(u8, redirected, marker));

    try test_rig.rexOpen(other, r.rig.host(), s, b, .{ .url = auth, .forward = .{ .port = served, .host = "localhost" } });
    try test_pointer.spinUntil(Forwarding{ .win = win, .children = 3, .failures = 1 }, Forwarding.reached);
    try testing.expectEqual(@as(usize, 5), r.opened.urls.items.len);

    try other.call("client.perform", .{ .client_id = r.rig.host().client_id.?, .action = "client.url.open", .args = .{ .url = asked } });
    try r.opened.wait(6);
    try testing.expectEqualStrings(r.opened.urls.items[3], r.opened.urls.items[5]);

    const idle = try printedPort(r.term, "idle ");
    try test_rig.rexOpen(other, r.rig.host(), s, b, .{ .url = auth, .forward = .{ .port = idle, .host = "localhost" } });
    try r.opened.wait(7);

    r.rig.write(r.term, "\x03");
    try test_pointer.spinUntil(Forwarding{ .win = win, .children = 3, .failures = 1 }, Forwarding.reached);
    var idle_held = false;
    for (win.fwd.children.items) |ch| {
        try testing.expect(ch.listen != back);
        if (ch.listen == idle) idle_held = !ch.stopped;
    }
    try testing.expect(idle_held);

    r.rig.write(r.term, "clear; python3 -I -c \"import socket as k, sys; a = k.create_server(('127.0.0.1', 0)); print('li' + 'sten %d;' % a.getsockname()[1], 'http://local' + 'host:%d/' % a.getsockname()[1], flush=True); sys.stdin.readline(); b = k.create_server(('127.0.0.1', 0)); print('la' + 'ter %d;' % b.getsockname()[1], flush=True); sys.stdin.readline()\"\r");
    const first = try printedPort(r.term, "listen ");
    var first_text: [8]u8 = undefined;
    const first_title = try std.fmt.bufPrintSentinel(&first_text, "{d}", .{first}, 0);
    try test_pointer.spinUntil(PortsHeld{ .h = h, .b = b, .needle = try std.fmt.bufPrint(&needle_buf, "\"port\":{d},", .{first}) }, PortsHeld.reached);
    const children = win.fwd.children.items.len;

    var prefix_text: [8]u8 = undefined;
    const prefix = try std.fmt.bufPrintSentinel(&prefix_text, "{s}", .{first_title[0 .. first_title.len - 1]}, 0);
    win.run(.{ .action = .forward_port });
    c.gtk_editable_set_text(@ptrCast(win.palette.entry), prefix.ptr);
    c.gtk_editable_set_position(@ptrCast(win.palette.entry), 2);
    const shown = win.palette.shown.len;
    const rows = win.palette.rows;
    const picked = win.palette.selected();
    r.rig.write(r.term, "\n");
    const later = try printedPort(r.term, "later ");
    try test_pointer.spinUntil(PortsHeld{ .h = h, .b = b, .needle = try std.fmt.bufPrint(&needle_buf, "\"port\":{d},", .{later}) }, PortsHeld.reached);
    try testing.expectEqualStrings(prefix, std.mem.span(c.gtk_editable_get_text(@ptrCast(win.palette.entry))));
    try testing.expectEqual(@as(c_int, 2), c.gtk_editable_get_position(@ptrCast(win.palette.entry)));
    try testing.expectEqual(shown, win.palette.shown.len);
    try testing.expectEqual(rows, win.palette.rows);
    try testing.expectEqual(picked, win.palette.selected());
    c.g_signal_emit_by_name(win.palette.entry, "activate");
    try testing.expectEqual(children + 1, win.fwd.children.items.len);
    var target_buf: [32]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&target_buf, "localhost:{s}", .{prefix}), win.fwd.children.items[children].target);

    win.run(.{ .action = .forward_port });
    test_rig.enterText(win, first_title);
    try testing.expectEqual(children + 2, win.fwd.children.items.len);
    try testing.expectEqualStrings(try std.fmt.bufPrint(&target_buf, "localhost:{d}", .{first}), win.fwd.children.items[children + 1].target);
    try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, "http://localhost:");
    try r.opened.wait(8);
    try testing.expectEqual(children + 2, win.fwd.children.items.len);
    try testing.expectEqual(win.fwd.children.items[children + 1].port.?, forward.listenPort(r.opened.urls.items[7]).?);
    r.rig.write(r.term, "\x03");

    try signInFailures(r, other, s, b);
}

test "a ctrl+click on a host file's path in a remote pane downloads it into Downloads and opens it, never overwriting; a folder says why not; a download cancelled mid-stream, or the desk's window closed while its file is made, leaves no file; rex open's file URL downloads and opens the same way, from a session this desk has never shown too" {
    const r = try Remote.open();
    defer r.close();
    const win = r.rig.win.?;
    // The runtime directory the launcher made for this run, shared with its
    // rex: a short path, so a printed one fits a row.
    const run_dir = try test_rig.env("XDG_RUNTIME_DIR");
    var host_buf: [512]u8 = undefined;
    const host_file = try std.fmt.bufPrintSentinel(&host_buf, "{s}/nom-dl.bin", .{run_dir}, 0);
    var bytes: [204800]u8 = undefined;
    var prng = std.Random.DefaultPrng.init(os.monotonicNs());
    prng.random().bytes(&bytes);
    if (c.g_file_set_contents(host_file.ptr, &bytes, bytes.len, null) == 0) return error.TestNotWritten;
    var dir_buf: [512]u8 = undefined;
    const downloads = try std.fmt.bufPrintSentinel(&dir_buf, "{s}/nom-downloads", .{run_dir}, 0);
    _ = c.g_mkdir_with_parents(downloads.ptr, 0o700);
    var folder_buf: [512]u8 = undefined;
    const folder = try std.fmt.bufPrintSentinel(&folder_buf, "{s}/nom-dir", .{run_dir}, 0);
    _ = c.g_mkdir_with_parents(folder.ptr, 0o700);
    win.downloads_dir = downloads;
    // The paths alone on a cleared screen; the typed line splits them, so
    // only the output shows them whole.
    var line_buf: [1024]u8 = undefined;
    r.rig.write(r.term, try std.fmt.bufPrint(&line_buf, "clear; echo {s}/nom-\"\"dl.bin; echo {s}/nom-\"\"dir\r", .{ run_dir, run_dir }));
    try test_rig.waitScreen(r.term, "/nom-dl.bin ");
    try test_rig.waitScreen(r.term, "/nom-dir ");

    for ([_][]const u8{ "nom-dl.bin", "nom-dl (1).bin" }, 1..) |name, n| {
        try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, host_file);
        try test_pointer.spinUntil(Opened.Count{ .list = &r.opened.files, .n = n }, Opened.Count.reached);
        var want_buf: [600]u8 = undefined;
        const want = try std.fmt.bufPrintSentinel(&want_buf, "{s}/{s}", .{ downloads, name }, 0);
        try testing.expectEqualStrings(want, r.opened.files.items[n - 1]);
        var title_buf: [64]u8 = undefined;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&title_buf, "Downloaded {s}", .{name}), (test_rig.toastOf(win, .{ .download = n }) orelse return error.TestNoDownloadToast).title);
        try testing.expect(Holds.reached(.{ .path = want, .want = &bytes }));
    }

    try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, folder);
    try r.rig.until(.{ .toast = .{ .win = win, .key = .{ .download_failed = 3 } } });
    const failed = test_rig.toastOf(win, .{ .download_failed = 3 }).?;
    try testing.expectEqualStrings("Couldn't download", failed.title);
    try testing.expect(std.mem.indexOf(u8, failed.body, "not a regular file") != null);
    try testing.expectEqual(@as(usize, 2), r.opened.files.items.len);
    try testing.expectEqual(@as(usize, 0), win.downloads.items.len);

    // Cancel once the file is made and its stream has begun: the partial
    // file goes, and nothing opens it.
    var made_buf: [600]u8 = undefined;
    var deletions: test_rig.Deletions = .{ .path = try std.fmt.bufPrintSentinel(&made_buf, "{s}/nom-dl (2).bin", .{downloads}, 0) };
    deletions.watch();
    defer deletions.stop();
    try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, host_file);
    const Streaming = struct {
        fn reached(w: *Window) bool {
            return w.downloads.items.len == 1 and w.downloads.items[0].job != null;
        }
    };
    try test_pointer.spinUntil(win, Streaming.reached);
    const cancel = (win.toasts.rowOf(.{ .download = 4 }) orelse return error.TestNoToastRow).buttons[0];
    // Emitted, so no main-loop turn lets the stream end before the cancel.
    c.g_signal_emit_by_name(cancel, "clicked");
    try r.rig.until(.{ .deleted = &deletions });
    try testing.expect(c.g_file_test(deletions.path.ptr, c.G_FILE_TEST_EXISTS) == 0);
    try testing.expectEqual(@as(usize, 2), r.opened.files.items.len);
    try testing.expectEqual(@as(usize, 0), win.downloads.items.len);

    const other = try Rig.openClient(try test_rig.env("NOM_GUI_TEST_REX2"));
    defer other.close();
    var spaced_buf: [512]u8 = undefined;
    const spaced = try std.fmt.bufPrintSentinel(&spaced_buf, "{s}/nom open.txt", .{run_dir}, 0);
    if (c.g_file_set_contents(spaced.ptr, "open", 4, null) == 0) return error.TestNotWritten;
    var url_buf: [600]u8 = undefined;
    try test_rig.rexOpen(other, r.rig.host(), r.term.pane.session, r.term.pane.block, .{ .url = try std.fmt.bufPrint(&url_buf, "file://{s}/nom%20open.txt", .{run_dir}) });
    try test_pointer.spinUntil(Opened.Count{ .list = &r.opened.files, .n = 3 }, Opened.Count.reached);

    try other.call("session.create", .{ .label = "unshown", .initial_windows = .{.{ .layout = .{ .block = .{ .flavor = "com.superlogical.terminal.shell" } } }} });
    const Unshown = struct {
        h: *store_mod.Host,
        s: api.SessionId = undefined,
        b: api.BlockId = undefined,
        fn reached(u: *@This()) bool {
            for (u.h.sessions.items) |held| if (std.mem.eql(u8, held.label, "unshown")) for (u.h.listedBlocks(held.id)) |lb| if (lb.block_id) |id| {
                u.s = held.id;
                u.b = id;
                return true;
            };
            return false;
        }
    };
    var unshown: Unshown = .{ .h = r.rig.host() };
    try test_pointer.spinUntil(&unshown, Unshown.reached);
    try test_rig.rexOpen(other, r.rig.host(), unshown.s, unshown.b, .{ .url = try std.fmt.bufPrint(&url_buf, "file://{s}/nom%20open.txt", .{run_dir}) });
    try test_pointer.spinUntil(Opened.Count{ .list = &r.opened.files, .n = 4 }, Opened.Count.reached);

    // The desk's window goes once rex has answered, while the file is made:
    // the file, once made, is deleted, and nothing streams into it.
    deletions.n = 0;
    try ctrlClickOn(r.rig.keyboard(), r.pointer, r.term, host_file);
    const Making = struct {
        fn reached(w: *Window) bool {
            return w.downloads.items.len == 1 and w.downloads.items[0].owner == null and w.downloads.items[0].job == null;
        }
    };
    try test_pointer.spinUntil(win, Making.reached);
    c.gtk_window_destroy(@ptrCast(win.window));
    try r.rig.until(.{ .deleted = &deletions });
    try testing.expect(c.g_file_test(deletions.path.ptr, c.G_FILE_TEST_EXISTS) == 0);
}

/// Puts files on the window's clipboard, as a file manager's copy does.
fn copyFiles(win: *Window, paths: []const [:0]const u8) void {
    var list: ?*c.GSList = null;
    for (paths) |p| list = c.g_slist_append(list, c.g_file_new_for_path(p.ptr));
    const files = c.gdk_file_list_new_from_list(list);
    var value = std.mem.zeroes(c.GValue);
    _ = c.g_value_init(&value, c.gdk_file_list_get_type());
    c.g_value_take_boxed(&value, files);
    c.gdk_clipboard_set_value(c.gtk_widget_get_clipboard(win.window), &value);
    c.g_value_unset(&value);
}

/// The upload toast's title as it was seen, and the file's name typed at
/// the pane: rex types the paths once the batch has landed.
const Landed = struct {
    win: *Window,
    term: *TerminalWidget,
    serial: u64,
    name: []const u8,
    seen: bool = false,

    fn reached(self: *Landed) bool {
        if (test_rig.toastOf(self.win, .{ .upload = self.serial })) |t| {
            var want: [64]u8 = undefined;
            if (std.mem.eql(u8, t.title, std.fmt.bufPrint(&want, "Uploading {s}", .{self.name}) catch "")) self.seen = true;
        }
        var screen: [64 * 1024]u8 = undefined;
        return std.mem.indexOf(u8, test_rig.screenText(self.term, &screen), self.name) != null;
    }
};

const Holds = struct {
    path: [*:0]const u8,
    want: []const u8,

    fn reached(s: @This()) bool {
        var contents: [*c]u8 = null;
        var len: usize = 0;
        if (c.g_file_get_contents(s.path, &contents, &len, null) == 0) return false;
        defer c.g_free(contents);
        return std.mem.eql(u8, contents[0..len], s.want);
    }
};

const Copied = struct {
    win: *Window,
    serial: u64,
    title: []const u8,
    holds: Holds,
    seen: bool = false,

    fn reached(self: *Copied) bool {
        if (test_rig.toastOf(self.win, .{ .upload = self.serial })) |t| {
            if (std.mem.startsWith(u8, t.title, self.title) and std.mem.endsWith(u8, t.body, " copied") and t.buttons[0] != null) self.seen = true;
        }
        return self.win.uploads.items.len == 0 and self.holds.reached();
    }
};

const Named = struct {
    dir: [:0]const u8,
    prefix: []const u8,
    out: *[600]u8,
    path: ?[:0]const u8 = null,

    fn reached(self: *Named) bool {
        const dir = c.g_dir_open(self.dir.ptr, 0, null) orelse return false;
        defer c.g_dir_close(dir);
        while (c.g_dir_read_name(dir)) |name| {
            const entry = std.mem.span(name);
            if (!std.mem.startsWith(u8, entry, self.prefix)) continue;
            self.path = std.fmt.bufPrintSentinel(self.out, "{s}/{s}", .{ self.dir, entry }, 0) catch return false;
            return true;
        }
        return false;
    }
};

fn browserAt(rig: *Rig, term: *TerminalWidget, dir: []const u8, direction: []const u8, others: []const test_rig.Block) !test_rig.Block {
    const anchor = try test_rig.Block.of(rig, term);
    _ = rig.host().callWith("session.new_split", .{ .session_id = term.pane.session, .anchor_id = term.pane.block, .direction = direction, .side = "after", .layout = .{ .block = .{ .flavor = "com.superlogical.fs.browser", .options = .{ .working_dir = dir } } }, .focus = false }, .none);
    return rig.tabAppears(anchor, others);
}

fn dropActive(widget: *c.GtkWidget) bool {
    return c.gtk_widget_get_state_flags(widget) & c.GTK_STATE_FLAG_DROP_ACTIVE != 0;
}

fn dropInactive(widget: *c.GtkWidget) bool {
    return !dropActive(widget);
}

fn undragged(area: *c.GtkWidget) bool {
    return !test_pointer.dragging(area);
}

fn outlined(win: *Window, area: *c.GtkWidget) !bool {
    const frame = try test_rig.Pixels.read(area);
    defer frame.deinit();
    return test_rig.near(frame.at(frame.width / 2, 0), win.chrome().chromePalette().focus);
}

fn dragOver(rig: *Rig, from: *TerminalWidget, paths: []const [:0]const u8, onto: *TerminalWidget) !void {
    var list: ?*c.GSList = null;
    for (paths) |path| list = c.g_slist_append(list, c.g_file_new_for_path(path.ptr));
    const source = c.gtk_drag_source_new().?;
    c.gtk_drag_source_set_actions(source, c.GDK_ACTION_COPY);
    const provider = c.gdk_content_provider_new_typed(c.gdk_file_list_get_type(), c.gdk_file_list_new_from_list(list));
    c.gtk_drag_source_set_content(source, provider);
    c.g_object_unref(provider);
    c.gtk_event_controller_set_propagation_phase(@ptrCast(source), c.GTK_PHASE_CAPTURE);
    c.gtk_widget_add_controller(from.area, @ptrCast(source));
    defer c.gtk_widget_remove_controller(from.area, @ptrCast(source));
    const drag = try PaneDrag.start(rig, from);
    defer drag.stop();
    try drag.hold(.{ 1, 1 });
    try drag.pointer.moveTo(from.area, 60, 50);
    try test_pointer.spinUntil(from.area, test_pointer.dragging);
    try drag.over(from, "drop-over-terminal.png");

    const win = rig.win.?;
    const host = rig.host();
    const up = host.conn;
    host.conn = .connecting;
    try drag.pointer.moveTo(onto.area, 60, 30);
    try test_pointer.spinUntil(from.area, dropInactive);
    try test_pointer.spinUntil(from.area, test_pointer.untaken);
    try testing.expect(!dropActive(onto.area));
    try test_rig.framesPainted(win.window);
    try testing.expect(!try outlined(win, onto.area));
    try test_rig.Pixels.save(win.window, "drop-over-host-down.png");
    host.conn = up;
    try drag.pointer.moveTo(from.area, 60, 50);
    try test_pointer.spinUntil(from.area, dropActive);

    try drag.over(onto, "drop-over-browser.png");
    try drag.pointer.release();
    try test_pointer.spinUntil(onto.area, dropInactive);
}

const PaneDrag = struct {
    rig: *Rig,
    pointer: test_pointer.Pointer,
    from: *TerminalWidget,
    since: u64,
    tick: c.guint,

    const asked_method = "com.superlogical.fs.drag";

    fn start(rig: *Rig, from: *TerminalWidget) !PaneDrag {
        const window = rig.win.?.window;
        const tick = c.gtk_widget_add_tick_callback(window, @ptrCast(&test_pointer.keepTicking), null, null);
        return .{ .rig = rig, .pointer = try test_pointer.Pointer.start(window), .from = from, .since = rig.store.now(), .tick = tick };
    }

    fn stop(self: PaneDrag) void {
        self.pointer.stop();
        c.gtk_widget_remove_tick_callback(self.rig.win.?.window, self.tick);
    }

    fn asks(self: PaneDrag) usize {
        return self.rig.sent(asked_method, self.since);
    }

    fn answered(self: PaneDrag, count: usize) !void {
        const Answered = struct {
            row: PaneDrag,
            count: usize,
            fn reached(s: @This()) bool {
                return s.row.asks() == s.count and s.row.rig.win.?.waiting(.lift) == 0;
            }
        };
        try test_pointer.spinUntilTimed(Answered{ .row = self, .count = count }, Answered.reached);
    }

    fn pressed(term: *TerminalWidget) bool {
        return term.latched != null;
    }

    fn unpressed(term: *TerminalWidget) bool {
        return term.latched == null;
    }

    fn hold(self: PaneDrag, cell: [2]usize) !void {
        try pane_test.pointAtCell(self.pointer, self.from, cell[0], cell[1]);
        try self.pointer.press();
        try test_pointer.spinUntil(self.from, pressed);
        try test_pointer.spinUntil(self.from.area, test_pointer.dragArmed);
    }

    fn move(self: PaneDrag, cell: [2]usize) !void {
        const at = pane_test.cellCentre(self.from, cell[0], cell[1]);
        try self.pointer.moveTo(self.from.area, at[0], at[1]);
    }

    fn askUnread(self: PaneDrag, name: []const u8) !store_mod.Outcome {
        const Unread = struct {
            rig: *Rig,
            answer: ?store_mod.Outcome = null,
            fn reached(s: *@This()) bool {
                s.rig.store.pump();
                const waits = &s.rig.win.?.waits;
                const answers = &s.rig.host().outcomes;
                for (answers.items, 0..) |o, i| if (waits.get(o.owner)) |w| if (w == .lift) {
                    s.answer = answers.orderedRemove(i);
                    return true;
                };
                return false;
            }
        };
        const cell = try cellOf(self.from, name);
        try self.hold(cell);
        try self.move(.{ cell[0] + 4, cell[1] });
        var unread: Unread = .{ .rig = self.rig };
        try test_pointer.spinUntilTimed(&unread, Unread.reached);
        return unread.answer.?;
    }

    fn land(self: PaneDrag, answer: store_mod.Outcome) !void {
        try self.rig.host().outcomes.append(self.rig.store.alloc, answer);
        self.rig.landViews();
    }

    fn letGo(self: PaneDrag) !void {
        try self.pointer.release();
        try test_pointer.spinUntil(self.from, unpressed);
    }

    fn pick(self: *PaneDrag, name: []const u8) !*c.GdkDrag {
        const cell = try cellOf(self.from, name);
        self.since = self.rig.store.now();
        try self.hold(cell);
        try self.move(.{ cell[0] + 4, cell[1] });
        try self.answered(1);
        const told = self.rig.sent("block.event", self.since);
        try self.move(.{ cell[0] + 6, cell[1] });
        try test_pointer.spinUntil(self.from.area, test_pointer.dragging);
        try testing.expect(self.from.latched == null);
        try testing.expectEqual(told + 1, self.rig.sent("block.event", self.since));
        return c.gtk_drag_source_get_drag(test_pointer.dragSource(self.from.area).?).?;
    }

    fn over(self: PaneDrag, term: *TerminalWidget, capture: []const u8) !void {
        try self.pointer.moveTo(term.area, 40, 40);
        try test_pointer.spinUntil(term.area, dropActive);
        try test_pointer.spinUntil(self.from.area, test_pointer.copyable);
        try test_rig.framesPainted(self.rig.win.?.window);
        try testing.expect(try outlined(self.rig.win.?, term.area));
        try test_rig.Pixels.save(self.rig.win.?.window, capture);
    }
};

fn fileOf(content: *c.GdkContentProvider) ?[]const u8 {
    var value = std.mem.zeroes(c.GValue);
    _ = c.g_value_init(&value, c.gdk_file_list_get_type());
    defer c.g_value_unset(&value);
    if (c.gdk_content_provider_get_value(content, &value, null) == 0) return null;
    const files = c.gdk_file_list_get_files(@ptrCast(c.g_value_get_boxed(&value)));
    defer c.g_slist_free(files);
    return std.mem.span(c.g_file_peek_path(@ptrCast(files.*.data)));
}

const Typed = struct {
    term: *TerminalWidget,
    path: []const u8,

    fn reached(s: @This()) bool {
        var screen: [64 * 1024]u8 = undefined;
        var joined: [64 * 1024]u8 = undefined;
        const text = test_rig.screenText(s.term, &screen);
        const breaks = std.mem.replace(u8, text, "\n", "", &joined);
        return std.mem.indexOf(u8, joined[0 .. text.len - breaks], s.path) != null;
    }
};

test "a terminal refuses a pasted folder, alone or among files, with Rex.app's sentence and sends nothing; a file browser takes a folder, a pasted image and a dragged file, its pane outlined while they are over it, and says a file it can't read, rex's reason for a drop it refuses, a connection lost before rex answers and a drop too large to send; a row dragged out of a browser copies onto the browser beside it and types its own path on a terminal, whose scrolled view comes back to the bottom, with its file for any app, while a click, a button let go before rex answers, a row's answer come late to the next press, a double click and a cell with nothing on it drag nothing, and its own pane and one whose plugin went down as it landed take none; a pasted file on a terminal shows Uploading and is gone once its path is typed; a chooser's files are read as a drop is; Copy Block ID puts the focused block's id on the clipboard and says so" {
    const rig = try Rig.open("");
    defer rig.close();
    const term = try rig.newSession();
    const win = rig.win.?;
    const run_dir = try test_rig.env("XDG_RUNTIME_DIR");
    var file_buf: [512]u8 = undefined;
    const file_path = try std.fmt.bufPrintSentinel(&file_buf, "{s}/nom-up.txt", .{run_dir}, 0);
    if (c.g_file_set_contents(file_path.ptr, "up", 2, null) == 0) return error.TestNotWritten;
    var dir_buf: [512]u8 = undefined;
    const folder = try std.fmt.bufPrintSentinel(&dir_buf, "{s}/nom-up-dir", .{run_dir}, 0);
    _ = c.g_mkdir_with_parents(folder.ptr, 0o700);

    for ([_][]const [:0]const u8{ &.{folder}, &.{ file_path, folder } }, 1..) |paths, serial| {
        copyFiles(win, paths);
        win.run(.{ .action = .paste });
        _ = try rig.expectToast(.{ .upload_failed = serial }, "Couldn't upload", "nom-up-dir can't be uploaded. Try a selection of regular files.");
        try testing.expectEqual(@as(usize, 0), win.uploads.items.len);
    }
    try testing.expect(c.gtk_widget_get_visible(win.tabs.frames.get(term.pane.block).?.header.uploads) == 0);

    // The chooser's answer (Insert File…) is a list model of the same files,
    // checked off the main thread and answered with the pane they are for.
    const Read = struct {
        answer: test_rig.Answer = .{ .what = "the chooser's files" },
        to: ?upload_paste.Key = null,
        got: upload_paste.Got = .nothing,

        fn done(ctx: *anyopaque, to: upload_paste.Key, got: upload_paste.Got) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.to = to;
            self.got = got;
            self.answer.done = true;
        }
    };
    const chosen = c.g_list_store_new(c.g_file_get_type());
    defer c.g_object_unref(chosen);
    for ([_][:0]const u8{ file_path, folder }) |path| {
        const gfile = c.g_file_new_for_path(path.ptr);
        defer c.g_object_unref(gfile);
        c.g_list_store_append(chosen, gfile);
        var read: Read = .{};
        upload_paste.filesOfModel(testing.allocator, @ptrCast(chosen), .{ .host = rig.host().handle, .block = term.pane.block }, win.launches, .{ .ctx = &read, .func = Read.done });
        try rig.until(.{ .answer = &read.answer });
        const got = read.got;
        defer upload_paste.free(testing.allocator, got);
        try testing.expect(read.to.?.block.eql(term.pane.block));
        if (path.ptr == file_path.ptr) {
            try testing.expectEqualStrings("nom-up.txt", got.files[0].name);
        } else try testing.expectEqualStrings("nom-up-dir", got.refused.name);
    }

    var into_buf: [512]u8 = undefined;
    const into = try std.fmt.bufPrintSentinel(&into_buf, "{s}/nom-into", .{run_dir}, 0);
    _ = c.g_mkdir_with_parents(into.ptr, 0o700);
    var inner_buf: [600]u8 = undefined;
    const inner = try std.fmt.bufPrintSentinel(&inner_buf, "{s}/inner.txt", .{folder}, 0);
    if (c.g_file_set_contents(inner.ptr, "in", 2, null) == 0) return error.TestNotWritten;
    const browser = try browserAt(rig, term, into, "vertical", &.{});
    var got_buf: [600]u8 = undefined;
    copyFiles(win, &.{folder});
    win.run(.{ .action = .paste, .block = browser.block });
    try test_pointer.spinUntilTimed(Holds{ .path = try std.fmt.bufPrintSentinel(&got_buf, "{s}/nom-up-dir/inner.txt", .{into}, 0), .want = "in" }, Holds.reached);
    try test_pointer.spinUntilTimed(Gone{ .win = win }, Gone.reached);
    for (win.toasts.queue.items.items) |t| try testing.expect(t.key != .upload);
    try testing.expect(test_rig.toastOf(win, .{ .upload_failed = 3 }) == null);

    const pixels = [_]u8{ 0x11, 0x22, 0x33, 0xff };
    const data = c.g_bytes_new(&pixels, pixels.len);
    defer c.g_bytes_unref(data);
    const texture = c.gdk_memory_texture_new(1, 1, c.GDK_MEMORY_R8G8B8A8, data, pixels.len);
    defer c.g_object_unref(texture);
    const png = c.gdk_texture_save_to_png_bytes(@ptrCast(texture));
    defer c.g_bytes_unref(png);
    var png_len: usize = 0;
    const png_at: [*]const u8 = @ptrCast(c.g_bytes_get_data(png, &png_len));
    c.gdk_clipboard_set_texture(c.gtk_widget_get_clipboard(win.window), @ptrCast(texture));
    win.run(.{ .action = .paste, .block = browser.block });
    var named_buf: [600]u8 = undefined;
    var named: Named = .{ .dir = into, .prefix = "pasted-image-", .out = &named_buf };
    try test_pointer.spinUntilTimed(&named, Named.reached);
    var pasted: Copied = .{ .win = win, .serial = 4, .title = "Copying pasted-image-", .holds = .{ .path = named.path.?, .want = png_at[0..png_len] } };
    try test_pointer.spinUntilTimed(&pasted, Copied.reached);
    try testing.expect(c.gtk_widget_get_visible(win.tabs.frames.get(browser.block).?.header.uploads) == 0);

    var locked_buf: [512]u8 = undefined;
    const locked = try std.fmt.bufPrintSentinel(&locked_buf, "{s}/nom-secret", .{run_dir}, 0);
    if (c.g_file_set_contents(locked.ptr, "no", 2, null) == 0) return error.TestNotWritten;
    _ = linux.chmod(locked.ptr, 0);
    copyFiles(win, &.{locked});
    win.run(.{ .action = .paste, .block = browser.block });
    _ = try rig.expectToast(.{ .upload_failed = 5 }, "Couldn't copy nom-secret", "It can't be read.");
    try testing.expectEqual(@as(usize, 0), win.uploads.items.len);

    const host = rig.host();
    copyFiles(win, &.{file_path});
    win.run(.{ .action = .paste, .block = browser.block });
    try test_pointer.spinUntil(win, askingRex);
    const copying = test_rig.toastOf(win, .{ .upload = 6 }).?;
    try testing.expectEqualStrings("Copying nom-up.txt", copying.title);
    try testing.expectEqualStrings("", copying.body);
    try testing.expect(copying.buttons[0] == null);
    try host.outcomes.append(rig.store.alloc, .{ .owner = win.uploads.items[0].owner, .id = 0, .result = .lost });
    _ = try rig.expectToast(.{ .upload_failed = 6 }, "Couldn't copy nom-up.txt", "The connection to the host dropped.");
    try testing.expect(test_rig.toastOf(win, .{ .upload = 6 }) == null);

    _ = linux.chmod(into.ptr, 0o500);
    copyFiles(win, &.{file_path});
    win.run(.{ .action = .paste, .block = browser.block });
    try rig.until(.{ .toast = .{ .win = win, .key = .{ .upload_failed = 7 } } });
    const refused = test_rig.toastOf(win, .{ .upload_failed = 7 }).?;
    try testing.expectEqualStrings("Couldn't copy", refused.title);
    try testing.expect(std.mem.indexOf(u8, refused.body, "you may not write to this folder") != null);
    _ = linux.chmod(into.ptr, 0o700);

    var long_buf: [512]u8 = undefined;
    const long = try std.fmt.bufPrintSentinel(&long_buf, "{s}/{s}", .{ run_dir, &@as([200]u8, @splat('n')) }, 0);
    if (c.g_file_set_contents(long.ptr, "n", 1, null) == 0) return error.TestNotWritten;
    copyFiles(win, &@as([3000][:0]const u8, @splat(long)));
    win.run(.{ .action = .paste, .block = browser.block });
    _ = try rig.expectToast(.{ .upload_failed = 8 }, "Couldn't copy", "Too many items at once.");
    try testing.expectEqual(@as(usize, 0), win.uploads.items.len);

    var dragged_buf: [512]u8 = undefined;
    const dragged = try std.fmt.bufPrintSentinel(&dragged_buf, "{s}/nom-dragged", .{run_dir}, 0);
    if (c.g_file_set_contents(dragged.ptr, "drag", 4, null) == 0) return error.TestNotWritten;
    try dragOver(rig, term, &.{dragged}, try browser.shown(rig));
    try test_pointer.spinUntilTimed(Holds{ .path = try std.fmt.bufPrintSentinel(&got_buf, "{s}/nom-dragged", .{into}, 0), .want = "drag" }, Holds.reached);
    try test_pointer.spinUntilTimed(Gone{ .win = win }, Gone.reached);
    copyFiles(win, &.{file_path});
    host.typed = null;
    win.run(.{ .action = .paste, .remote = true });
    try testing.expect(host.typed == null);
    win.run(.{ .action = .paste });
    try testing.expect(host.typed.?.block.eql(term.pane.block));
    var landed: Landed = .{ .win = win, .term = term, .serial = 10, .name = "nom-up.txt" };
    try test_pointer.spinUntil(&landed, Landed.reached);
    try testing.expect(landed.seen);
    try test_pointer.spinUntil(Gone{ .win = win }, Gone.reached);
    try testing.expect(test_rig.toastOf(win, .{ .upload = 10 }) == null);
    try testing.expect(test_rig.toastOf(win, .{ .upload_failed = 10 }) == null);

    var beside_buf: [512]u8 = undefined;
    const beside_dir = try std.fmt.bufPrintSentinel(&beside_buf, "{s}/nom-beside", .{run_dir}, 0);
    _ = c.g_mkdir_with_parents(beside_dir.ptr, 0o700);
    const beside = try (try browserAt(rig, term, beside_dir, "horizontal", &.{browser})).shown(rig);
    const source = try browser.shown(rig);
    try test_rig.waitScreen(source, "nom-dragged");
    rig.write(term, "\x15seq 1 99; echo d''one\r");
    try test_rig.waitScreen(term, "done");
    {
        var row = try PaneDrag.start(rig, source);
        defer row.stop();
        const cell = try cellOf(source, "nom-dragged");

        try row.hold(cell);
        try row.letGo();
        try testing.expectEqual(@as(usize, 0), row.asks());

        const blank: [2]usize = .{ 4, source.last_fit.?.grid_rows - 3 };
        try row.hold(blank);
        try row.move(.{ blank[0] + 4, blank[1] });
        try row.answered(1);
        const moves = rig.sent("block.event", row.since);
        try row.move(.{ blank[0] + 8, blank[1] });
        try row.letGo();
        try testing.expectEqual(moves + 2, rig.sent("block.event", row.since));
        try testing.expectEqual(@as(usize, 1), row.asks());

        const other = try cellOf(source, "nom-up.txt");
        try row.hold(other);
        try row.move(.{ other[0] + 4, other[1] });
        try row.pointer.release();
        try row.answered(2);
        try testing.expect(source.lifting == null);
        try testing.expect(!test_pointer.dragging(source.area));

        for (0..2) |_| {
            try row.hold(blank);
            try row.move(.{ blank[0] + 4, blank[1] });
            try row.letGo();
        }
        try testing.expectEqual(@as(usize, 3), row.asks());
        try row.answered(3);

        rig.views_held = true;
        const early = try row.askUnread("nom-dragged");
        try row.letGo();
        try row.hold(other);
        try row.land(early);
        try testing.expect(source.lifting.?.lift == null);
        try row.letGo();
        for ([_][2]usize{ .{ 0, 1 }, .{ 1, 0 } }) |order| {
            rig.views_held = true;
            const late = try row.askUnread("nom-dragged");
            try row.letGo();
            const answers = [_]store_mod.Outcome{ late, try row.askUnread("nom-up.txt") };
            for (order, 0..) |which, landed_before| {
                try row.land(answers[which]);
                const held = if (source.lifting.?.lift) |lift| std.fs.path.basename(fileOf(lift.content).?) else "nothing";
                try testing.expectEqualStrings(if (which == 1 or landed_before == 1) "nom-up.txt" else "nothing", held);
            }
            try row.letGo();
        }

        const drag = try row.pick("nom-dragged");
        const from_browser = try std.fmt.bufPrintSentinel(&got_buf, "{s}/nom-dragged", .{into}, 0);
        try testing.expect(test_rig.says(c.gtk_drag_icon_get_child(@ptrCast(c.gtk_drag_icon_get_for_drag(drag))), "nom-dragged"));
        try testing.expectEqualStrings(from_browser, fileOf(c.gdk_drag_get_content(drag).?) orelse return error.TestNoFile);
        try row.over(term, "lift-over-terminal.png");
        try row.move(cell);
        try test_pointer.spinUntil(term.area, dropInactive);
        try test_pointer.spinUntil(source.area, test_pointer.untaken);
        try testing.expect(!dropActive(source.area));
        try test_rig.framesPainted(win.window);
        try testing.expect(!try outlined(win, source.area));
        try test_rig.Pixels.save(win.window, "lift-over-its-own-pane.png");
        try row.over(beside, "lift-over-browser.png");
        try row.pointer.release();
        try test_pointer.spinUntil(win, placing);
        try testing.expectEqualStrings("Copying nom-dragged", test_rig.toastOf(win, .{ .upload = win.upload_serial }).?.title);
        var landed_buf: [600]u8 = undefined;
        try test_pointer.spinUntilTimed(Holds{ .path = try std.fmt.bufPrintSentinel(&landed_buf, "{s}/nom-dragged", .{beside_dir}, 0), .want = "drag" }, Holds.reached);
        try test_pointer.spinUntilTimed(Gone{ .win = win }, Gone.reached);
        try testing.expect(test_rig.toastOf(win, .{ .upload_failed = win.upload_serial }) == null);
        try test_rig.waitScreen(beside, "Copied");
        try test_rig.framesPainted(win.window);
        try test_rig.Pixels.save(win.window, "lift-copied.png");

        _ = try row.pick("nom-up.txt");
        try row.pointer.moveTo(term.area, 40, 40);
        try test_pointer.spinUntil(source.area, test_pointer.copyable);
        const tab: TabKey = .{ .host = host.key.?, .window = host.view(term.pane.session).?.windowOf(term.pane.block).?.window_id.? };
        try win.attention.markUnread(win.alloc, tab);
        term.pane.send(.{ .scroll = -2 });
        try pane_test.waitBack(term, 2);
        try row.pointer.release();
        try test_pointer.spinUntil(win, placing);
        try testing.expect(test_rig.toastOf(win, .{ .upload = win.upload_serial }) == null);
        try pane_test.waitBack(term, 0);
        var typed_buf: [600]u8 = undefined;
        const typed = try std.fmt.bufPrintSentinel(&typed_buf, "{s}/nom-up.txt", .{into}, 0);
        try test_pointer.spinUntil(Typed{ .term = term, .path = typed }, Typed.reached);
        try test_pointer.spinUntilTimed(Gone{ .win = win }, Gone.reached);
        try testing.expect(!win.attention.unread.contains(tab));
        try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.terminal.upload_begin", row.since));
        try test_rig.framesPainted(win.window);
        try test_rig.Pixels.save(win.window, "lift-typed.png");
        try testing.expect(test_rig.toastOf(win, .{ .upload_failed = win.upload_serial }) == null);

        _ = try row.pick("nom-dragged");
        try row.pointer.moveTo(beside.area, 40, 40);
        try test_pointer.spinUntil(source.area, test_pointer.copyable);
        rig.views_held = true;
        const target = @constCast(host.view(beside.pane.session).?.windowOf(beside.pane.block).?.block(beside.pane.block).?);
        target.availability = .{ .reason = "plugin_crashed" };
        try row.pointer.release();
        try test_pointer.spinUntil(source.area, undragged);
        target.availability = null;
        rig.landViews();
        try testing.expectEqual(@as(usize, 0), rig.sent("com.superlogical.fs.drop", row.since));

        _ = try row.pick("nom-up.txt");
        try row.pointer.moveTo(beside.area, 40, 40);
        try test_pointer.spinUntil(source.area, test_pointer.copyable);
        _ = c.g_remove(typed.ptr);
        try row.pointer.release();
        try test_pointer.spinUntil(win, placing);
        _ = try rig.expectToast(.{ .upload_failed = win.upload_serial }, "Couldn't copy nom-up.txt", "It can't be read.");
    }

    // Run on a session the window doesn't show, it acts on no pane of the
    // shown one.
    win.run(.{ .action = .copy_id, .on = .{ .host = rig.host(), .session = try rig.sessionOn(rig.host(), "not-shown") } });
    try testing.expect(test_rig.toastOf(win, .block_id_copied) == null);
    win.run(.{ .action = .copy_id });
    try testing.expectEqualStrings("Copied block ID", test_rig.toastOf(win, .block_id_copied).?.title);
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings(&source.pane.block.text(), pane_test.localText(c.gtk_widget_get_clipboard(win.window).?, &buf));
}

fn writeNamed(buf: []u8, dir: []const u8, name: []const u8, contents: []const u8) ![:0]const u8 {
    const path = try std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ dir, name }, 0);
    try test_rig.writeFile(path, contents);
    return path;
}

fn uploadRow(win: *Window, n: usize) !*c.GtkWidget {
    var row = c.gtk_widget_get_first_child(win.uploads_popover.?.list);
    for (0..n) |_| row = c.gtk_widget_get_next_sibling(row orelse return error.TestNoRow);
    return row orelse error.TestNoRow;
}

fn uploadRows(win: *Window) usize {
    var row = c.gtk_widget_get_first_child(win.uploads_popover.?.list);
    var n: usize = 0;
    while (row) |held| : (row = c.gtk_widget_get_next_sibling(held)) n += 1;
    return n;
}

fn expectUpload(win: *Window, n: usize, name: []const u8, words: []const u8, percent: ?[]const u8) !void {
    const row = try uploadRow(win, n);
    var texts: [3][]const u8 = undefined;
    var drawn: usize = 0;
    test_rig.labelsOf(row, &texts, &drawn);
    try testing.expectEqualStrings(name, texts[0]);
    try testing.expectEqualStrings(words, texts[1]);
    try testing.expectEqual(percent != null, c.gtk_widget_get_visible(c.gtk_widget_get_last_child(row)) != 0);
    if (percent) |want| try testing.expectEqualStrings(want, texts[2]);
}

const Forgotten = struct {
    win: *Window,

    fn reached(s: Forgotten) bool {
        return s.win.uploaded.ended.items.len == 0;
    }
};

fn openUploads(rig: *Rig, pointer: test_pointer.Pointer, header: *const pane_header.Header) !void {
    try pointer.click(header.uploads);
    try rig.until(.{ .popover = .{ .win = rig.win.?, .kind = .ask, .open = true } });
}

fn closeUploads(rig: *Rig) !void {
    try rig.keyboard().press("escape");
    try rig.until(.{ .popover = .{ .win = rig.win.?, .kind = .ask, .open = false } });
}

fn startHeld(rig: *Rig, block: api.BlockId, paths: []const [:0]const u8) !void {
    const win = rig.win.?;
    rig.views_held = true;
    copyFiles(win, paths);
    win.run(.{ .action = .paste, .block = block });
    try test_pointer.spinUntil(win, sending);
}

test "a pane's Uploads button shows from its first upload, a press on it without the focus only focusing the pane, and opens Uploads, staying lit: the newest batch first, a file on its way at its percent and those behind at 0%, updated in place, six rows showing and the rest scrolling where they were; Clear leaves the files uploading and is dimmed when there are only those, keys typed then staying off the pane and Escape closing it, a key held in it typing nothing; a failed batch says why; a closed toast comes back only when another file lands, and its Cancel takes the batch's files off; rows stay through a move to another session and a host disconnected and connected again, and go with the pane" {
    const rig = try Rig.openWith("", .{ .keyboard = true, .fresh_prefs = true });
    defer rig.close();
    const keyboard = rig.keyboard();
    const win = rig.win.?;
    try rig.until(.{ .active = win });
    const host = rig.host();
    const term = try rig.newSession();
    const block = term.pane.block;
    const session = term.pane.session;
    const pointer = try test_pointer.Pointer.start(win.window);
    defer pointer.stop();
    win.run(.{ .action = .split_right });
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = block, .is = false }, test_rig.Focus.reached);
    const beside = win.tabs.focused.?;
    const header = &win.tabs.frames.get(block).?.header;
    const run_dir = try test_rig.env("XDG_RUNTIME_DIR");
    var map_buf: [512]u8 = undefined;
    const map = try writeNamed(&map_buf, run_dir, "harbor-map.svg", "<svg/>");

    try testing.expect(c.gtk_widget_get_visible(header.uploads) == 0);
    try startHeld(rig, block, &.{map});
    try testing.expect(c.gtk_widget_get_visible(header.uploads) != 0);
    try testing.expect(c.gtk_widget_get_visible(header.divider) != 0);
    try testing.expect(c.gtk_widget_get_visible(win.tabs.frames.get(beside).?.header.uploads) == 0);
    try testing.expectEqualStrings("Uploads", std.mem.span(c.gtk_widget_get_tooltip_text(header.uploads)));
    rig.landViews();
    try test_pointer.spinUntil(Gone{ .win = win }, Gone.reached);

    try testing.expectEqual(beside, win.tabs.focused.?);
    try pointer.click(header.uploads);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = block }, test_rig.Focus.reached);
    try testing.expect(win.popovers.asked() == null);
    const arrows = try test_rig.boundsIn(header.uploads, header.root);
    for ([_]f32{ 2, 29 }) |strip| {
        try pointer.moveTo(header.root, arrows.origin.x + arrows.size.width / 2, strip);
        try pointer.press();
        try pointer.release();
        try test_rig.framesRest(win);
        try testing.expect(win.popovers.asked() == null);
    }
    try openUploads(rig, pointer, header);
    try testing.expect(c.gtk_widget_has_css_class(header.uploads, "nom-held") != 0);
    try testing.expectEqual(@as(c_int, 24), c.gtk_widget_get_height(header.uploads));
    try testing.expectEqual(@as(usize, 1), uploadRows(win));
    try expectUpload(win, 0, "harbor-map.svg", "Uploaded", null);
    var watch: KeyWatch = .{ .window = win.window };
    watch.start(win);
    defer watch.stop();
    var asked: KeyWatch = .{ .window = win.popovers.ask };
    asked.start(win);
    defer asked.stop();
    const opened_from = rig.store.now();
    try asked.press(keyboard, "return");
    try test_rig.framesRest(win);
    try testing.expectEqual(@as(usize, 1), win.uploaded.ended.items.len);
    try testing.expectEqual(@as(usize, 0), rig.sent("client.key", opened_from));
    try pointer.click(try uploadRow(win, 0));
    try asked.press(keyboard, "v");
    try testing.expectEqual(@as(usize, 1), uploadRows(win));
    try closeUploads(rig);
    try testing.expect(c.gtk_widget_has_css_class(header.uploads, "nom-held") == 0);

    var soundings_buf: [512]u8 = undefined;
    const soundings = try writeNamed(&soundings_buf, run_dir, "harbor-soundings.png", "0123456789");
    var tables_buf: [512]u8 = undefined;
    const tables = try writeNamed(&tables_buf, run_dir, "tide-tables.csv", "tide");
    var pier_buf: [512]u8 = undefined;
    const pier = try writeNamed(&pier_buf, run_dir, "pier-north.png", "pier");
    try startHeld(rig, block, &.{ soundings, tables, pier });
    _ = try writeNamed(&tables_buf, run_dir, "tide-tables.csv", "changed while uploading");
    try openUploads(rig, pointer, header);
    try testing.expectEqual(@as(usize, 4), uploadRows(win));
    const drawn = c.pango_context_get_font_description(c.gtk_widget_get_pango_context(win.uploads_popover.?.list));
    try testing.expectEqual(@as(c_int, 14 * c.PANGO_SCALE), c.pango_font_description_get_size(drawn));
    try testing.expectEqual(@as(c_int, 500), @as(c_int, @intCast(c.pango_font_description_get_weight(drawn))));
    try test_pointer.spinUntil(win.uploads_popover.?.box, test_rig.laid);
    try test_rig.framesPainted(win.window);
    const unscrolled_width = c.gtk_widget_get_width(c.gtk_widget_get_ancestor(win.uploads_popover.?.box, c.gtk_popover_get_type()));
    win.uploads.items[0].shown.sent = 5;
    win.refresh();
    try expectUpload(win, 0, "harbor-soundings.png", "Uploading", "50%");

    const typed_from = rig.store.now();
    try pointer.click(win.uploads_popover.?.clear);
    try asked.press(keyboard, "z");
    try testing.expectEqual(@as(usize, 3), uploadRows(win));
    try testing.expect(c.gtk_widget_get_sensitive(win.uploads_popover.?.clear) == 0);
    try testing.expectEqual(@as(usize, 0), rig.sent("client.key", typed_from));
    try closeUploads(rig);

    try openUploads(rig, pointer, header);
    const held_from = rig.store.now();
    try keyboard.hold("escape");
    errdefer keyboard.lift("escape") catch {};
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });
    try watch.hear(test_keyboard.code("escape") + 8, 3);
    try keyboard.lift("escape");
    try testing.expectEqual(@as(usize, 0), rig.sent("client.key", held_from));
    try watch.press(keyboard, "q");
    try testing.expectEqual(@as(usize, 1), rig.sent("client.key", held_from));

    try openUploads(rig, pointer, header);
    const second = g.ref(try uploadRow(win, 1));
    defer g.unref(second);
    rig.landViews();
    try test_pointer.spinUntil(Gone{ .win = win }, Gone.reached);
    try expectUpload(win, 1, "tide-tables.csv", "The terminal refused the file. It may have changed while it was uploading.", null);
    try testing.expectEqual(win.theme.chromePalette().error_color, colourOf(test_rig.find(try uploadRow(win, 1), .{ .class = "nom-upload-words" }).?));
    try testing.expectEqual(second, try uploadRow(win, 1));
    try pointer.click(win.uploads_popover.?.clear);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });
    try testing.expect(c.gtk_widget_get_visible(header.uploads) == 0);
    try testing.expect(c.gtk_widget_get_visible(header.divider) == 0);

    var bufs: [8][512]u8 = undefined;
    var many: [8][:0]const u8 = undefined;
    for (&many, &bufs, 0..) |*path, *buf, i| {
        var name_buf: [32]u8 = undefined;
        path.* = try writeNamed(buf, run_dir, try std.fmt.bufPrint(&name_buf, "survey-{d}.txt", .{i}), "notes");
    }
    try startHeld(rig, block, &many);
    rig.landViews();
    try test_pointer.spinUntil(Gone{ .win = win }, Gone.reached);
    try startHeld(rig, block, &.{ soundings, pier });
    const serial = win.upload_serial;
    try openUploads(rig, pointer, header);
    try testing.expectEqual(@as(usize, 10), uploadRows(win));
    const view = win.uploads_popover.?;
    try test_pointer.spinUntil(view.scroller, test_rig.laid);
    try test_rig.framesPainted(win.window);
    const sixth = try test_rig.boundsIn(try uploadRow(win, 5), view.list);
    try testing.expectEqual(sixth.origin.y + sixth.size.height, @as(f32, @floatFromInt(c.gtk_widget_get_height(view.scroller))));
    try testing.expectEqual(unscrolled_width, c.gtk_widget_get_width(c.gtk_widget_get_ancestor(view.box, c.gtk_popover_get_type())));
    const scrolled = c.gtk_scrolled_window_get_vadjustment(@ptrCast(view.scroller));
    c.gtk_adjustment_set_value(scrolled, 40);
    const top = g.ref(try uploadRow(win, 0));
    defer g.unref(top);
    win.uploads.items[0].shown.sent = 5;
    win.refresh();
    try test_rig.framesPainted(win.window);
    try testing.expectEqual(@as(f64, 40), c.gtk_adjustment_get_value(scrolled));
    try testing.expectEqual(top, try uploadRow(win, 0));
    try closeUploads(rig);

    win.toasts.dismiss(.{ .upload = serial });
    win.uploads.items[0].shown.sent = 7;
    win.pump();
    try testing.expect(test_rig.toastOf(win, .{ .upload = serial }) == null);
    rig.landViews();
    try test_pointer.spinUntil(win, firstLanded);
    rig.views_held = true;
    try testing.expectEqualStrings("Uploading 2 files, 1 done", test_rig.toastOf(win, .{ .upload = serial }).?.title);
    try pointer.click((win.toasts.rowOf(.{ .upload = serial }) orelse return error.TestNoToastRow).buttons[0]);
    try test_pointer.spinUntil(Gone{ .win = win }, Gone.reached);
    try openUploads(rig, pointer, header);
    try testing.expectEqual(@as(usize, 8), uploadRows(win));
    try closeUploads(rig);
    rig.landViews();

    const annex = try rig.sessionOn(host, "harbor-annex");
    const moved = host.view(session).?.windowOf(block).?.window_id.?;
    _ = host.callWith("session.transfer_window", .{ .session_id = session, .window_id = moved, .to_session_id = annex }, .none);
    try test_pointer.spinUntil(Windows{ .h = host, .s = annex, .want = 2 }, Windows.reached);
    try pane_test.selectTab(rig, annex, moved);
    try rig.until(.{ .pane_drawn = .{ .rig = rig, .session = annex, .block = block } });
    const there = &win.tabs.frames.get(block).?.header;
    try pointer.click(there.button);
    try test_pointer.spinUntil(test_rig.Focus{ .win = win, .block = block }, test_rig.Focus.reached);
    try openUploads(rig, pointer, there);
    try testing.expectEqual(@as(usize, 8), uploadRows(win));
    _ = host.callWith("block.close", .{ .session_id = annex, .block_id = block }, .none);
    try rig.until(.{ .popover = .{ .win = win, .kind = .ask, .open = false } });
    try test_pointer.spinUntil(Forgotten{ .win = win }, Forgotten.reached);

    const two = try rig.second();
    const far = try rig.sessionOn(two, "harbor-far");
    try rig.showDrawn(two, far);
    const far_block = rig.findPane(far, null, true).?.pane.block;
    try startHeld(rig, far_block, &.{map});
    const dropped = win.upload_serial;
    win.run(.{ .action = .host_disconnect, .host = "two" });
    rig.landViews();
    try testing.expectEqual(@as(usize, 0), win.uploads.items.len);
    try testing.expect(test_rig.toastOf(win, .{ .upload_failed = dropped }) == null);
    win.run(.{ .action = .host_connect, .host = "two" });
    try rig.until(.{ .host_up = two });
    try rig.showDrawn(two, far);
    const back = &win.tabs.frames.get(far_block).?.header;
    try openUploads(rig, pointer, back);
    try expectUpload(win, 0, "harbor-map.svg", "The connection to the host dropped.", null);
}

const Gone = struct {
    win: *Window,
    fn reached(s: @This()) bool {
        return s.win.uploads.items.len == 0;
    }
};

fn askingRex(win: *Window) bool {
    return win.uploads.items.len == 1 and win.uploads.items[0].job == .asking;
}

fn placing(win: *Window) bool {
    return win.uploads.items.len == 1 and win.uploads.items[0].job == .placing;
}

fn sending(win: *Window) bool {
    return win.uploads.items.len == 1 and win.uploads.items[0].job == .sending;
}

fn firstLanded(win: *Window) bool {
    return sending(win) and win.uploads.items[0].shown.done == 1;
}

test "a folder dropped on a browser on another host streams as a tar with its links kept, its toast counting the bytes with Cancel, each item asked for in the session the browser is in by then; an unreadable file inside says so, Cancel keeps what landed and ends the rest with no failure, a toast closed meanwhile stays closed, and the pane closing says so; a row dragged there copies onto the browser beside it with no stream and offers other apps nothing" {
    const r = try Remote.open();
    defer r.close();
    const rig = r.rig;
    const win = rig.win.?;
    const run_dir = try test_rig.env("XDG_RUNTIME_DIR");
    var far_buf: [512]u8 = undefined;
    const far = try std.fmt.bufPrintSentinel(&far_buf, "{s}/nom-far", .{run_dir}, 0);
    var src_buf: [512]u8 = undefined;
    const src = try std.fmt.bufPrintSentinel(&src_buf, "{s}/nom-far-src", .{run_dir}, 0);
    var locked_buf: [512]u8 = undefined;
    const locked = try std.fmt.bufPrintSentinel(&locked_buf, "{s}/nom-far-locked", .{run_dir}, 0);
    for ([_][:0]const u8{ far, src, locked }) |dir| _ = c.g_mkdir_with_parents(dir.ptr, 0o700);
    var path_buf: [600]u8 = undefined;
    const inner = try std.fmt.bufPrintSentinel(&path_buf, "{s}/inner.txt", .{src}, 0);
    if (c.g_file_set_contents(inner.ptr, "in", 2, null) == 0) return error.TestNotWritten;
    const link = try std.fmt.bufPrintSentinel(&path_buf, "{s}/out", .{src}, 0);
    _ = linux.symlink("../nom-far-outside", link.ptr);
    const secret = try std.fmt.bufPrintSentinel(&path_buf, "{s}/secret", .{locked}, 0);
    if (c.g_file_set_contents(secret.ptr, "no", 2, null) == 0) return error.TestNotWritten;
    _ = linux.chmod(secret.ptr, 0);

    const elsewhere = try rig.sessionOn(rig.host(), "nom-elsewhere");
    const browser = try browserAt(rig, r.term, far, "vertical", &.{});
    var got_buf: [600]u8 = undefined;
    copyFiles(win, &.{src});
    win.run(.{ .action = .paste, .block = browser.block });
    try test_pointer.spinUntil(win, askingRex);
    win.uploads.items[0].to.session = elsewhere;
    var copied: Copied = .{ .win = win, .serial = 1, .title = "Copying nom-far-src", .holds = .{ .path = try std.fmt.bufPrintSentinel(&got_buf, "{s}/nom-far-src/inner.txt", .{far}, 0), .want = "in" } };
    try test_pointer.spinUntilTimed(&copied, Copied.reached);
    try testing.expect(copied.seen);
    var target: [64]u8 = undefined;
    const kept = try std.fmt.bufPrintSentinel(&path_buf, "{s}/nom-far-src/out", .{far}, 0);
    const n = linux.readlink(kept.ptr, &target, target.len);
    try testing.expectEqualStrings("../nom-far-outside", target[0..@min(n, target.len)]);
    try testing.expect(test_rig.toastOf(win, .{ .upload_failed = 1 }) == null);

    copyFiles(win, &.{locked});
    win.run(.{ .action = .paste, .block = browser.block });
    _ = try rig.expectToast(.{ .upload_failed = 2 }, "Couldn't copy nom-far-locked", "It can't be read.");

    var small_buf: [512]u8 = undefined;
    const small = try std.fmt.bufPrintSentinel(&small_buf, "{s}/nom-far-small", .{run_dir}, 0);
    if (c.g_file_set_contents(small.ptr, "small", 5, null) == 0) return error.TestNotWritten;
    var big_buf: [512]u8 = undefined;
    const big = try std.fmt.bufPrintSentinel(&big_buf, "{s}/nom-far-big", .{run_dir}, 0);
    const fd: i32 = @intCast(linux.open(big.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true }, 0o600));
    _ = linux.ftruncate(fd, 4 << 20);
    _ = linux.close(fd);
    copyFiles(win, &.{ small, big });
    win.run(.{ .action = .paste, .block = browser.block });
    try test_pointer.spinUntilTimed(win, firstLanded);
    const cancel = (win.toasts.rowOf(.{ .upload = 3 }) orelse return error.TestNoToastRow).buttons[0];
    c.g_signal_emit_by_name(cancel, "clicked");
    try testing.expect(test_rig.toastOf(win, .{ .upload = 3 }) == null);
    try test_pointer.spinUntilTimed(Gone{ .win = win }, Gone.reached);
    try testing.expect(test_rig.toastOf(win, .{ .upload_failed = 3 }) == null);
    try testing.expect(Holds.reached(.{ .path = try std.fmt.bufPrintSentinel(&path_buf, "{s}/nom-far-small", .{far}, 0), .want = "small" }));
    try testing.expectError(error.FileNotFound, std.Io.Dir.cwd().statFile(testing.io, try std.fmt.bufPrint(&path_buf, "{s}/nom-far-big", .{far}), .{}));

    var beside_buf: [512]u8 = undefined;
    const beside_dir = try std.fmt.bufPrintSentinel(&beside_buf, "{s}/nom-far-beside", .{run_dir}, 0);
    _ = c.g_mkdir_with_parents(beside_dir.ptr, 0o700);
    const beside = try (try browserAt(rig, r.term, beside_dir, "horizontal", &.{browser})).shown(rig);
    const from = try browser.shown(rig);
    try test_rig.waitScreen(from, "nom-far-small");
    {
        const streams = rig.store.now();
        var row = try PaneDrag.start(rig, from);
        defer row.stop();
        const drag = try row.pick("nom-far-small");
        try testing.expect(fileOf(c.gdk_drag_get_content(drag).?) == null);
        const other_apps = c.gdk_content_formats_union_serialize_mime_types(c.gdk_content_formats_ref(c.gdk_drag_get_formats(drag)));
        defer c.gdk_content_formats_unref(other_apps);
        var types: usize = 0;
        _ = c.gdk_content_formats_get_mime_types(other_apps, &types);
        try testing.expectEqual(@as(usize, 0), types);
        try row.over(beside, "lift-over-browser-elsewhere.png");
        const connects = rig.sent("data.connect", streams);
        try row.pointer.release();
        try test_pointer.spinUntilTimed(Holds{ .path = try std.fmt.bufPrintSentinel(&got_buf, "{s}/nom-far-small", .{beside_dir}, 0), .want = "small" }, Holds.reached);
        try test_pointer.spinUntilTimed(Gone{ .win = win }, Gone.reached);
        try testing.expectEqual(connects, rig.sent("data.connect", streams));
    }

    copyFiles(win, &.{ small, big });
    win.run(.{ .action = .paste, .block = browser.block });
    try test_pointer.spinUntilTimed(win, sending);
    win.toasts.dismiss(.{ .upload = 5 });
    try test_pointer.spinUntilTimed(win, firstLanded);
    try testing.expect(test_rig.toastOf(win, .{ .upload = 5 }) == null);
    _ = rig.host().callWith("block.close", .{ .session_id = r.term.pane.session, .block_id = browser.block }, .none);
    _ = try rig.expectToast(.{ .upload_failed = 5 }, "Couldn't copy nom-far-big", "The pane closed before the files arrived.");
}
