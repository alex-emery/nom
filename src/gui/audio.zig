//! Audio on this desk: the wanted microphone and speaker streams desk/audio.zig runs, each a rex stream with a GStreamer pipeline from the desktop's default input or to its default output, built, and with its stream stopped, on GLib's and GStreamer's threads.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const log = @import("../log.zig");
const rex = @import("../rex/host.zig");
const sound = @import("sound.zig");
const rex_audio = @import("../rex/audio.zig");
const endpoint = @import("../rex/endpoint.zig");
const desk_audio = @import("../desk/audio.zig");
const store_mod = @import("../desk/store.zig");
const Guarded = @import("../guarded.zig").Guarded;

const ca = std.heap.c_allocator;

pub const Devices = struct {
    source: ?[:0]const u8,
    sink: ?[:0]const u8,

    pub const desktop: Devices = .{ .source = "autoaudiosrc", .sink = "autoaudiosink" };
};

pub const Pipeline = struct {
    flavor: rex_audio.Flavor,
    description: [:0]u8,
    wake: rex.Wake,
    refs: std.atomic.Value(u32) = .init(2),
    failed: std.atomic.Value(bool) = .init(false),
    shared: Guarded(Shared),

    const Shared = struct {
        element: ?*c.GstElement = null,
        source: ?*c.GstElement = null,
        out: ?rex_audio.Pcm,
        closed: bool = false,
    };

    pub fn start(flavor: rex_audio.Flavor, devices: Devices, out: ?rex_audio.Pcm, wake: rex.Wake) ?*Pipeline {
        const self = make(flavor, devices, out, wake) orelse return null;
        if (!g.inThread(*Pipeline, void, self, build, sound.nothing, null, sound.answered, null)) {
            self.unref();
            self.unref();
            return null;
        }
        return self;
    }

    pub fn make(flavor: rex_audio.Flavor, devices: Devices, out: ?rex_audio.Pcm, wake: rex.Wake) ?*Pipeline {
        const device = (if (flavor == .microphone) devices.source else devices.sink) orelse {
            log.line(.nom, "audio-no-device", "flavor={t}", .{flavor});
            return null;
        };
        const f = flavor.format();
        const caps = "audio/x-raw,format=S16LE,rate={d},channels={d},layout=interleaved";
        const description = switch (flavor) {
            .microphone => std.fmt.allocPrintSentinel(ca, "{s} ! audioconvert ! audioresample ! " ++ caps ++ " ! appsink name=nom-out emit-signals=true sync=false drop=true max-buffers=50", .{ device, f.rate, f.channels }, 0),
            .speaker => std.fmt.allocPrintSentinel(ca, "appsrc name=nom-in is-live=true format=time do-timestamp=true max-bytes={d} leaky-type=downstream caps=" ++ caps ++ " ! audioconvert ! audioresample ! {s}", .{ f.bytesPerSecond() / 2, f.rate, f.channels, device }, 0),
        } catch return null;
        const self = ca.create(Pipeline) catch {
            ca.free(description);
            return null;
        };
        self.* = .{ .flavor = flavor, .description = description, .wake = wake, .shared = .{ .value = .{ .out = out } } };
        return self;
    }

    pub fn push(self: *Pipeline, bytes: []const u8) void {
        const shared = self.shared.lock();
        defer self.shared.unlock();
        const source = shared.source orelse return;
        const buffer = c.gst_buffer_new_memdup(bytes.ptr, bytes.len) orelse return;
        defer c.gst_mini_object_unref(@ptrCast(@alignCast(buffer)));
        var flow: c.GstFlowReturn = c.GST_FLOW_OK;
        c.g_signal_emit_by_name(source, "push-buffer", buffer, &flow);
    }

    pub fn pcm(self: *Pipeline) rex_audio.Pcm {
        return .{ .ctx = self, .func = pushed };
    }

    fn pushed(ctx: *anyopaque, bytes: []const u8) void {
        const self: *Pipeline = @ptrCast(@alignCast(ctx));
        self.push(bytes);
    }

    pub fn stop(self: *Pipeline) void {
        const shared = self.shared.lock();
        shared.closed = true;
        shared.out = null;
        const element = shared.element;
        const source = shared.source;
        shared.element = null;
        shared.source = null;
        self.shared.unlock();
        if (source) |s| c.gst_object_unref(s);
        if (element) |e| c.gst_object_call_async(@ptrCast(e), &sound.stop, null);
        self.unref();
    }

    pub fn hasFailed(self: *const Pipeline) bool {
        return self.failed.load(.acquire);
    }

    fn fail(self: *Pipeline) bool {
        if (self.failed.swap(true, .acq_rel)) return false;
        self.wake.func(self.wake.ctx);
        return true;
    }

    fn failedAt(self: *Pipeline, what: []const u8, err: [*c]c.GError) void {
        _ = self.fail();
        sound.failed(event, what, err);
    }

    fn ended(data: c.gpointer) bool {
        const self: *Pipeline = @ptrCast(@alignCast(data));
        return self.fail();
    }

    fn unref(self: *Pipeline) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        ca.free(self.description);
        ca.destroy(self);
    }

    fn unrefNotify(data: c.gpointer, _: ?*c.GClosure) callconv(.c) void {
        unrefData(data);
    }

    fn unrefData(data: c.gpointer) callconv(.c) void {
        const self: *Pipeline = @ptrCast(@alignCast(data));
        self.unref();
    }

    fn isClosed(self: *Pipeline) bool {
        defer self.shared.unlock();
        return self.shared.lock().closed;
    }

    pub fn build(self: *Pipeline) void {
        defer self.unref();
        if (!sound.gstLoaded()) return self.failedAt("init", null);
        var err: [*c]c.GError = null;
        const made = c.gst_parse_launch(self.description.ptr, &err) orelse return self.failedAt("parse", err);
        if (err) |e| c.g_error_free(e);
        const element: *c.GstElement = @ptrCast(@alignCast(c.gst_object_ref_sink(made)));
        const bin: *c.GstBin = @ptrCast(element);
        var source: ?*c.GstElement = null;
        switch (self.flavor) {
            .microphone => {
                const sink = c.gst_bin_get_by_name(bin, "nom-out") orelse {
                    self.failedAt("element", null);
                    return sound.stop(@ptrCast(element), null);
                };
                defer c.gst_object_unref(sink);
                _ = self.refs.fetchAdd(1, .acq_rel);
                _ = c.g_signal_connect_data(@ptrCast(sink), "new-sample", @ptrCast(&sampled), self, &unrefNotify, 0);
            },
            .speaker => source = c.gst_bin_get_by_name(bin, "nom-in") orelse {
                self.failedAt("element", null);
                return sound.stop(@ptrCast(element), null);
            },
        }
        const bus = c.gst_element_get_bus(element);
        _ = self.refs.fetchAdd(1, .acq_rel);
        c.gst_bus_set_sync_handler(bus, &sound.Posted(event, ended).handle, self, &unrefData);
        c.gst_object_unref(bus);
        if (self.isClosed()) {
            if (source) |s| c.gst_object_unref(s);
            return sound.stop(@ptrCast(element), null);
        }
        if (c.gst_element_set_state(element, c.GST_STATE_PLAYING) == c.GST_STATE_CHANGE_FAILURE) self.failedAt("state", null);
        const shared = self.shared.lock();
        if (shared.closed) {
            self.shared.unlock();
            if (source) |s| c.gst_object_unref(s);
            return sound.stop(@ptrCast(element), null);
        }
        shared.element = element;
        shared.source = source;
        self.shared.unlock();
    }

    fn sampled(sink: *c.GstElement, data: c.gpointer) callconv(.c) c.GstFlowReturn {
        const self: *Pipeline = @ptrCast(@alignCast(data));
        var got: ?*c.GstSample = null;
        c.g_signal_emit_by_name(sink, "pull-sample", &got);
        const sample = got orelse return c.GST_FLOW_EOS;
        defer c.gst_mini_object_unref(@ptrCast(@alignCast(sample)));
        const buffer = c.gst_sample_get_buffer(sample) orelse return c.GST_FLOW_OK;
        var map: c.GstMapInfo = undefined;
        if (c.gst_buffer_map(buffer, &map, c.GST_MAP_READ) == 0) return c.GST_FLOW_OK;
        defer c.gst_buffer_unmap(buffer, &map);
        const shared = self.shared.lock();
        defer self.shared.unlock();
        if (shared.out) |out| out.func(out.ctx, map.data[0..map.size]);
        return c.GST_FLOW_OK;
    }
};

const event = "audio-failed";

const Live = struct { owner: store_mod.Owner, stream: *rex_audio.Stream, pipeline: *Pipeline };

pub const Audio = struct {
    alloc: std.mem.Allocator,
    devices: Devices,
    lines: desk_audio.Lines,
    live: std.ArrayList(Live) = .empty,

    pub fn init(self: *Audio, alloc: std.mem.Allocator, store: *store_mod.Store, devices: Devices) void {
        self.* = .{ .alloc = alloc, .devices = devices, .lines = .{ .alloc = alloc, .store = store, .engine = .{ .ctx = self, .open = open, .close = close, .news = news, .grant = grant, .retry = retry } } };
    }

    pub fn deinit(self: *Audio) void {
        self.lines.deinit();
        self.live.deinit(self.alloc);
    }

    pub fn stream(self: *Audio, host: store_mod.HostHandle, flavor: rex_audio.Flavor) ?*rex_audio.Stream {
        return self.streamOf(self.lines.find(host, flavor) orelse return null);
    }

    fn streamOf(self: *const Audio, line: *const desk_audio.Line) ?*rex_audio.Stream {
        const at = self.liveOf(line.owner) orelse return null;
        return self.live.items[at].stream;
    }

    fn liveOf(self: *const Audio, owner: store_mod.Owner) ?usize {
        for (self.live.items, 0..) |l, i| if (l.owner == owner) return i;
        return null;
    }

    fn open(ctx: *anyopaque, line: *const desk_audio.Line, dial: endpoint.Try, ticket: [16]u8) bool {
        const self: *Audio = @ptrCast(@alignCast(ctx));
        if ((if (line.flavor == .microphone) self.devices.source else self.devices.sink) == null) return false;
        const wake = self.lines.store.wake;
        const live: Live = switch (line.flavor) {
            .microphone => blk: {
                const s = rex_audio.Stream.create(self.alloc, .microphone, ticket, dial, wake, null, self.lines.store.waits_ms) catch return false;
                const p = Pipeline.start(.microphone, self.devices, s.into(), wake) orelse {
                    s.destroy();
                    return false;
                };
                break :blk .{ .owner = line.owner, .stream = s, .pipeline = p };
            },
            .speaker => blk: {
                const p = Pipeline.start(.speaker, self.devices, null, wake) orelse return false;
                const s = rex_audio.Stream.create(self.alloc, .speaker, ticket, dial, wake, p.pcm(), self.lines.store.waits_ms) catch {
                    p.stop();
                    return false;
                };
                break :blk .{ .owner = line.owner, .stream = s, .pipeline = p };
            },
        };
        self.live.append(self.alloc, live) catch {
            stopLive(live);
            return false;
        };
        return true;
    }

    fn close(ctx: *anyopaque, line: *const desk_audio.Line) void {
        const self: *Audio = @ptrCast(@alignCast(ctx));
        const at = self.liveOf(line.owner) orelse return;
        stopLive(self.live.swapRemove(at));
    }

    fn stopLive(live: Live) void {
        switch (live.stream.flavor) {
            .microphone => {
                live.pipeline.stop();
                if (!g.inThread(*rex_audio.Stream, void, live.stream, rex_audio.Stream.destroy, sound.nothing, null, sound.answered, null)) live.stream.destroy();
            },
            .speaker => if (!g.inThread(Live, void, live, stopSpeaker, sound.nothing, null, sound.answered, null)) stopSpeaker(live),
        }
    }

    fn stopSpeaker(live: Live) void {
        live.stream.destroy();
        live.pipeline.stop();
    }

    fn news(ctx: *anyopaque, line: *const desk_audio.Line) rex_audio.News {
        const self: *Audio = @ptrCast(@alignCast(ctx));
        const at = self.liveOf(line.owner) orelse return .{ .ended = .dropped };
        const live = self.live.items[at];
        if (live.pipeline.hasFailed()) return .{ .ended = .failed_here };
        return live.stream.news();
    }

    fn grant(ctx: *anyopaque, line: *const desk_audio.Line, ticket: ?[16]u8) void {
        const self: *Audio = @ptrCast(@alignCast(ctx));
        (self.streamOf(line) orelse return).grant(ticket);
    }

    fn retry(ctx: *anyopaque, line: *const desk_audio.Line) void {
        const self: *Audio = @ptrCast(@alignCast(ctx));
        (self.streamOf(line) orelse return).retry();
    }
};
