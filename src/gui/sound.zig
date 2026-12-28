//! Plays an event's sound from the freedesktop sound theme at the configured volume, through a GStreamer playbin3 on GLib's and GStreamer's threads.
const std = @import("std");
const builtin = @import("builtin");
const g = @import("gobject.zig");
const c = g.c;
const log = @import("../log.zig");

/// A test machine plays nothing: its windows count the sounds asked for.
pub var silent = builtin.is_test;

/// A sound asked for: its name in the theme, and its volume, 0 to 100.
pub const Sound = struct { name: [:0]const u8 = "", volume: u7 = 0 };

/// How many sounds were asked for, played or not, and the last one: the
/// window tests read them.
pub var played: usize = 0;
pub var last: Sound = .{};

/// A playing pipeline's data under this key is the sound's own reference to
/// it: whichever thread takes it first ends the sound.
const live = "nom-sound-live";

/// GStreamer's init, once a run: 1 once it loaded, 2 once it failed.
var gst_init: c.gsize = 0;

const tag = "sound-failed";

/// Plays `name`'s file from the sound theme: `$XDG_DATA_DIRS/sounds/freedesktop/stereo/<name>.oga`.
/// A theme without it plays nothing. `volume` is 0 to 100. `name` must
/// outlive the sound: the callers pass notify.sound's literals. Nothing of
/// GStreamer runs here: one GTask finds the file and starts it, and its
/// answer on the main loop does nothing.
pub fn play(name: [:0]const u8, volume: u7) void {
    played += 1;
    last = .{ .name = name, .volume = volume };
    if (silent) return;
    _ = g.inThread(Sound, void, last, start, nothing, null, answered, null);
}

pub fn nothing(_: void) void {}

pub fn answered(_: ?*anyopaque, _: void) void {}

/// On GLib's worker: loads GStreamer the first time, then sets a playbin3
/// with the file, audio only at its own software volume, playing. Its bus
/// drops every message, and the first end-of-stream or error ends the sound.
fn start(sound: Sound) void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = find(&buf, sound.name) orelse return;
    if (!gstLoaded()) return;
    var err: [*c]c.GError = null;
    const uri = c.g_filename_to_uri(path.ptr, null, &err) orelse return failed(tag, "uri", err);
    defer c.g_free(uri);
    const made = c.gst_element_factory_make("playbin3", null) orelse return failed(tag, "playbin3", null);
    // The worker's reference lasts until set_state returns: an error posted
    // inside it may already have ended the sound.
    const pipeline: *c.GstElement = @ptrCast(@alignCast(c.gst_object_ref_sink(made)));
    defer c.gst_object_unref(pipeline);
    c.g_object_set(pipeline, "uri", uri, "volume", @as(f64, @floatFromInt(sound.volume)) / 100.0, @as(?*anyopaque, null));
    // Without soft-volume, a sink with no volume of its own plays at full.
    c.gst_util_set_object_arg(@ptrCast(pipeline), "flags", "audio+soft-volume");
    c.g_object_set_data(@ptrCast(pipeline), live, c.gst_object_ref(pipeline));
    const bus = c.gst_element_get_bus(pipeline);
    c.gst_bus_set_sync_handler(bus, &Posted(tag, soundEnded).handle, pipeline, null);
    c.gst_object_unref(bus);
    // A failure that posted an error has already ended the sound and said so.
    if (c.gst_element_set_state(pipeline, c.GST_STATE_PLAYING) == c.GST_STATE_CHANGE_FAILURE and end(pipeline)) failed(tag, "state", null);
}

/// Whether GStreamer loaded: its init runs once a run, on the first sound's
/// worker, and a failure is logged once and kept.
pub fn gstLoaded() bool {
    if (c.g_once_init_enter(&gst_init) != 0) {
        var err: [*c]c.GError = null;
        const loaded = c.gst_init_check(null, null, &err) != 0;
        if (!loaded) failed(tag, "init", err);
        c.g_once_init_leave(&gst_init, if (loaded) 1 else 2);
    }
    return @atomicLoad(c.gsize, &gst_init, .acquire) == 1;
}

pub fn Posted(comptime event: []const u8, comptime ended: fn (c.gpointer) bool) type {
    return struct {
        pub fn handle(_: [*c]c.GstBus, message: [*c]c.GstMessage, data: c.gpointer) callconv(.c) c.GstBusSyncReply {
            defer c.gst_message_unref(message);
            switch (message.*.type) {
                c.GST_MESSAGE_EOS => _ = ended(data),
                c.GST_MESSAGE_ERROR => if (ended(data)) {
                    var err: [*c]c.GError = null;
                    c.gst_message_parse_error(message, &err, null);
                    failed(event, "stream", err);
                },
                else => {},
            }
            return c.GST_BUS_DROP;
        }
    };
}

fn soundEnded(data: c.gpointer) bool {
    return end(@ptrCast(@alignCast(data)));
}

/// Takes the sound's reference and hands it to `stop` on GStreamer's own
/// pool, the first time only: a pipeline can't be stopped from its own
/// streaming thread.
fn end(pipeline: *c.GstElement) bool {
    const sound = c.g_object_steal_data(@ptrCast(pipeline), live) orelse return false;
    c.gst_object_call_async(@ptrCast(@alignCast(sound)), &stop, null);
    return true;
}

pub fn stop(object: [*c]c.GstObject, _: c.gpointer) callconv(.c) void {
    _ = c.gst_element_set_state(@ptrCast(object), c.GST_STATE_NULL);
    c.gst_object_unref(object);
}

pub fn failed(event: []const u8, what: []const u8, err: [*c]c.GError) void {
    const e = err orelse return log.line(.nom, event, "what={s}", .{what});
    defer c.g_error_free(e);
    log.line(.nom, event, "what={s} err={s}:{d}", .{ what, std.mem.span(c.g_quark_to_string(e.*.domain)), e.*.code });
}

fn find(buf: []u8, name: []const u8) ?[:0]const u8 {
    if (c.g_get_user_data_dir()) |dir| if (exists(buf, std.mem.span(dir), name)) |path| return path;
    const dirs = c.g_get_system_data_dirs() orelse return null;
    var i: usize = 0;
    while (dirs[i] != null) : (i += 1) if (exists(buf, std.mem.span(dirs[i]), name)) |path| return path;
    return null;
}

fn exists(buf: []u8, dir: []const u8, name: []const u8) ?[:0]const u8 {
    const path = std.fmt.bufPrintSentinel(buf, "{s}/sounds/freedesktop/stereo/{s}.oga", .{ dir, name }, 0) catch return null;
    return if (c.g_file_test(path.ptr, c.G_FILE_TEST_IS_REGULAR) != 0) path else null;
}
