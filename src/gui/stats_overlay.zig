//! The stats overlay: the desk's window's frames from its frame clock, and while shown each terminal pane's stats label, the probe and Check Pane.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const os = @import("../os.zig");
const watch = @import("../watch.zig");
const log = @import("../log.zig");
const api = @import("../rex/api.zig");
const store_mod = @import("../desk/store.zig");
const diagnostics = @import("../desk/diagnostics.zig");
const tailHash = @import("../term/terminal.zig").tailHash;
const pane_mod = @import("../term/pane.zig");
const terminal_widget = @import("terminal_widget.zig");
const TerminalWidget = terminal_widget.TerminalWidget;
const Window = @import("window.zig").Window;

const ms = std.time.ns_per_ms;

/// The desk's window's frames: from before-paint to after-paint the main
/// thread is in `frame`, GTK's layout, snapshot, render and swap.
pub const Frames = struct {
    count: u64 = 0,
    last_ns: u64 = 0,
    clock: ?*c.GdkFrameClock = null,
    label: ?watch.Label = null,
    /// The count at the last read, for frames per second.
    read_count: u64 = 0,
    read_ns: u64 = 0,

    pub fn follow(self: *Frames, window: *c.GtkWidget) void {
        g.connect(window, "realize", &realized, self);
        if (c.gtk_widget_get_realized(window) != 0) self.attach(window);
    }

    fn attach(self: *Frames, window: *c.GtkWidget) void {
        const clock = c.gtk_widget_get_frame_clock(window) orelse return;
        if (self.clock == clock) return;
        self.clock = clock;
        g.connect(clock, "before-paint", &beforePaint, self);
        g.connect(clock, "after-paint", &afterPaint, self);
    }

    fn realized(window: *c.GtkWidget, data: ?*anyopaque) callconv(.c) void {
        from(data).attach(window);
    }

    fn beforePaint(_: *c.GdkFrameClock, data: ?*anyopaque) callconv(.c) void {
        from(data).label = watch.main.mark.label(.frame, 0);
    }

    fn afterPaint(_: *c.GdkFrameClock, data: ?*anyopaque) callconv(.c) void {
        const self = from(data);
        if (self.label) |old| watch.main.mark.back(old);
        self.label = null;
        self.count += 1;
        self.last_ns = os.monotonicNs();
    }

    fn from(data: ?*anyopaque) *Frames {
        return @ptrCast(@alignCast(data.?));
    }

    fn read(self: *Frames, now_ns: u64) diagnostics.Window {
        var out: diagnostics.Window = .{ .gl_vendor = terminal_widget.gl_names.vendor, .gl_renderer = terminal_widget.gl_names.renderer, .frames_per_s = perSecond(self.count, now_ns, &self.read_count, &self.read_ns) };
        if (self.last_ns != 0) out.last_frame_ns = now_ns -| self.last_ns;
        const clock = self.clock orelse return out;
        out.gdk_fps = @floatCast(c.gdk_frame_clock_get_fps(clock));
        const t = c.gdk_frame_clock_get_current_timings(clock) orelse return out;
        out.refresh_ns = @as(u64, @intCast(@max(c.gdk_frame_timings_get_refresh_interval(t), 0))) * std.time.ns_per_us;
        const presented = c.gdk_frame_timings_get_presentation_time(t);
        if (presented > 0) out.delay_ns = @as(u64, @intCast(@max(presented - c.gdk_frame_timings_get_frame_time(t), 0))) * std.time.ns_per_us;
        return out;
    }
};

/// The rate of a count since the last call, which moves the mark.
fn perSecond(count: u64, now_ns: u64, last_count: *u64, last_ns: *u64) f32 {
    defer {
        last_count.* = count;
        last_ns.* = now_ns;
    }
    if (last_ns.* == 0 or now_ns <= last_ns.*) return 0;
    return @as(f32, @floatFromInt(count -| last_count.*)) * std.time.ns_per_s / @as(f32, @floatFromInt(now_ns - last_ns.*));
}

pub fn snapshot(win: *Window, now_ns: u64, a: std.mem.Allocator) !diagnostics.Snapshot {
    const wall = log.systemNow(null);
    const stalls = &watch.main.stalls;
    const hosts = try a.alloc(diagnostics.Host, win.store.hosts.items.len);
    for (win.store.hosts.items, hosts) |h, *out| out.* = hostOf(h, now_ns);
    var panes: std.ArrayList(diagnostics.Pane) = .empty;
    for (win.tabs.terms()) |f| if (f.term) |t| try panes.append(a, paneOf(t, win.store.hosts.items, now_ns));
    return .{
        .wall_ms = wall.wall_ms,
        .offset_s = wall.offset_s,
        .now_ms = @truncate(now_ns / ms),
        .app = .{ .stalls = stalls.count.load(.monotonic), .longest_ms = stalls.longest_ms.load(.monotonic), .longest_in = @fromBackingInt(stalls.longest_label.load(.monotonic)), .longest_at_ms = stalls.longest_at_ms.load(.monotonic) },
        .window = win.frames.read(now_ns),
        .hosts = hosts,
        .panes = panes.items,
    };
}

pub fn hostOf(h: *store_mod.Host, now_ns: u64) diagnostics.Host {
    const link = &h.link.line.stats;
    const answer = h.answer.read();
    return .{
        .label = h.name,
        .conn = switch (h.conn) {
            .connecting => .connecting,
            .up => .up,
            .down => .down,
            .paused => .paused,
        },
        .down = if (h.conn == .down) h.conn.down.reason else null,
        .up_ns = link.up_since.age(now_ns),
        .event_ns = if (h.last_event_rx_ns != 0) now_ns -| h.last_event_rx_ns else null,
        .probe_ns = h.probe.rtt_ns,
        .probe_wait_ns = if (h.probe.sent_ns != 0) now_ns -| h.probe.sent_ns else null,
        .answer_ns = answer.last,
        .answer_max_ns = answer.max,
        .lag_ns = h.lag.read().last,
        .pending = @intCast(h.pending.count()),
        .pending_mark = h.pending_mark.mark.read(),
    };
}

fn paneOf(t: *TerminalWidget, hosts: []const *store_mod.Host, now_ns: u64) diagnostics.Pane {
    const st = &t.pane.stats;
    const drawn = &t.stats;
    const reject = st.reject_reason.load(.monotonic);
    var steps: diagnostics.Steps = undefined;
    for (&steps, 0..) |*at, i| at.* = st.steps[i].age(now_ns);
    return .{
        .serial = st.serial,
        .host = for (hosts, 0..) |h, i| {
            if (h.session(t.pane.session) != null) break i;
        } else null,
        .open_ns = now_ns -| (st.stampOf(.made) orelse now_ns),
        .rx_bytes = st.stream_bytes.load(.monotonic),
        .last_byte_ns = st.last_byte.age(now_ns),
        .undrawn_ns = if (st.oldestUndrawn()) |at| now_ns -| at else null,
        .connects = st.connects.load(.monotonic),
        .resumes = st.resumes.load(.monotonic),
        .fresh = st.fresh.load(.monotonic),
        .close_code = st.close_code.load(.monotonic),
        .reject = if (reject == 0) null else reject - 1,
        .err = st.errorName(),
        .stream_open = st.stream_open.load(.monotonic),
        .tries = st.tries.load(.monotonic),
        .worker = t.pane.worker_watch.mark.read(),
        .hold = t.pane.hold_watch.mark.read(),
        .steps = steps,
        .drain_max_ns = st.drain.takeRecent(),
        .build_ns = st.build.read().last,
        .draw_ns = drawn.draw.read().last,
        .cells = drawn.cells,
        .bytes_to_drawn_ns = drawn.bytes_to_drawn.read().last,
        .publish_to_drawn_ns = drawn.publish_to_drawn.read().last,
        .draws_per_s = perSecond(drawn.draws, now_ns, &drawn.read_draws, &drawn.read_ns),
    };
}

/// A Check Pane in flight, then its reading, shown for 30 s.
const Check = struct {
    serial: u32,
    host: store_mod.HostHandle,
    block: api.BlockId,
    asked_ns: u64,
    nom: ?pane_mod.Checked = null,
    reading: ?diagnostics.Reading = null,
    read_ns: u64 = 0,
};

/// The window-wide stats overlay: a label on each terminal pane of the
/// shown tab, ticking every 500 ms while shown, and nothing while hidden.
pub const Overlay = struct {
    shown: bool = false,
    timer: c.guint = 0,
    ticks: u64 = 0,
    probe_ns: u64 = 0,
    serial: u32 = 0,
    check: ?Check = null,

    pub const tick_ms = 500;
    const probe_every_ns = 2 * std.time.ns_per_s;
    const check_wait_ns = 2 * std.time.ns_per_s;
    const check_shown_ns = 30 * std.time.ns_per_s;

    pub fn toggle(self: *Overlay, win: *Window) void {
        if (self.shown) self.hide(win) else self.show(win);
    }

    fn show(self: *Overlay, win: *Window) void {
        if (self.shown) return;
        self.shown = true;
        self.timer = c.g_timeout_add(tick_ms, &onTick, win);
        self.tick(win);
    }

    fn hide(self: *Overlay, win: *Window) void {
        self.stop();
        self.shown = false;
        for (win.tabs.terms()) |f| f.setStats(null);
    }

    pub fn stop(self: *Overlay) void {
        g.stopSource(&self.timer);
    }

    fn onTick(data: ?*anyopaque) callconv(.c) c.gboolean {
        const win: *Window = @ptrCast(@alignCast(data));
        win.stats.tick(win);
        return 1;
    }

    fn tick(self: *Overlay, win: *Window) void {
        self.ticks += 1;
        const now = os.monotonicNs();
        if (win.shownHost()) |h| if (h.probe.sent_ns == 0 and now -| self.probe_ns >= probe_every_ns) {
            h.sendProbe();
            self.probe_ns = now;
        };
        self.settle(win, now);
        var arena = std.heap.ArenaAllocator.init(win.alloc);
        defer arena.deinit();
        const snap = snapshot(win, now, arena.allocator()) catch return;
        var i: usize = 0;
        for (win.tabs.terms()) |f| if (f.term) |t| {
            defer i += 1;
            var buf: [4096]u8 = undefined;
            var w: std.Io.Writer = .fixed(buf[0 .. buf.len - 1]);
            const shown: ?diagnostics.Shown = if (self.check) |ch| if (ch.reading) |r| if (ch.block.eql(t.pane.block)) .{ .reading = r, .age_ns = now -| ch.read_ns } else null else null else null;
            diagnostics.lines(&w, &snap, &snap.panes[i], shown) catch {};
            buf[w.end] = 0;
            f.setStats(buf[0..w.end :0]);
        };
    }

    /// Check Pane on the focused pane: rex's four calls and the worker's
    /// answer; the overlay shows itself to show the reading.
    pub fn startCheck(self: *Overlay, win: *Window, h: *store_mod.Host, session: api.SessionId, t: *TerminalWidget) void {
        self.serial = @max(self.serial +% 1, 1);
        self.check = .{ .serial = self.serial, .host = h.handle, .block = t.pane.block, .asked_ns = os.monotonicNs() };
        h.check(self.serial, session, t.pane.block);
        t.pane.send(.check);
        self.show(win);
    }

    /// The worker's answer, taken in servePanes; one to an earlier check
    /// is dropped.
    pub fn nomChecked(self: *Overlay, block: api.BlockId, got: pane_mod.Checked) void {
        const ch = if (self.check) |*held| held else return;
        if (ch.reading == null and ch.block.eql(block) and got.at_ns >= ch.asked_ns) ch.nom = got;
    }

    /// Reads the check once both sides answered, or at 2 s with what came;
    /// a reading is shown for 30 s.
    fn settle(self: *Overlay, win: *Window, now: u64) void {
        const ch = if (self.check) |*held| held else return;
        if (ch.reading != null) {
            if (now -| ch.read_ns >= check_shown_ns) self.check = null;
            return;
        }
        const frame = win.tabs.frames.get(ch.block) orelse {
            self.check = null;
            return;
        };
        const t = frame.term orelse return;
        const h = win.store.host(ch.host) orelse {
            self.check = null;
            return;
        };
        const rex = &h.checking;
        const ours = rex.serial == ch.serial;
        if (!(ours and rex.complete() and ch.nom != null) and now -| ch.asked_ns < check_wait_ns) return;
        const screen = if (ch.nom) |n| n.screen else null;
        var side: diagnostics.RexSide = .{};
        if (ours) {
            side = .{ .version_ns = rex.version_ns, .sync = rex.sync, .alternate = rex.alternate, .process = rex.process, .exit_code = rex.exit_code, .too_large = rex.too_large };
            if (rex.text) |text| if (screen) |held| {
                side.hash = tailHash(text, held.rows);
            };
            h.closeCheck();
        }
        const nom: ?diagnostics.NomAnswer = if (ch.nom) |_| .{ .side = if (screen) |held| .{ .sync = held.sync, .alternate = held.alternate, .hash = held.hash } else null } else null;
        const st = &t.pane.stats;
        const r = diagnostics.read(side, nom, st.last_byte.age(now), t.pane.worker_watch.mark.read());
        ch.reading = r;
        ch.read_ns = now;
        log.line(.{ .pane = st.serial }, "check", "block={f} screen={t} sync={t} rex_hash={x} nom_hash={x} rex_sync={?} nom_sync={?} rex_alt={?} nom_alt={?} process={f} exit={?d} rex_ms={?d} nom_ms={?d}", .{
            ch.block,
            r.screen,
            r.sync,
            side.hash orelse 0,
            if (screen) |held| held.hash else 0,
            side.sync,
            if (screen) |held| held.sync else null,
            side.alternate,
            if (screen) |held| held.alternate else null,
            log.q(r.process.text()),
            r.exit_code,
            if (side.version_ns) |v| v / ms else null,
            if (ch.nom) |n| (n.at_ns -| ch.asked_ns) / ms else null,
        });
    }
};
