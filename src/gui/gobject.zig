//! The GTK C bindings, with GObject ref, unref, signal connect, a method bound as a signal's handler (bind, bind3), CSS class, visibility, label text, a left-aligned label (label), a flat icon button (flatButton), icon, scroll-into-view, point-in-another-widget, a revealer's place in a box past those leaving, drag content and GLib source helpers, GTK's word on whether the desktop allows animation, and a GTask helper that runs a function on GLib's worker pool.
//! Building block: GObject helpers.
const std = @import("std");

pub const c = @import("gtk_c");

pub fn ref(pointer: anytype) @TypeOf(pointer) {
    return @ptrCast(@alignCast(c.g_object_ref(@ptrCast(pointer))));
}

pub fn unref(pointer: anytype) void {
    c.g_object_unref(@ptrCast(pointer));
}

pub fn setClass(widget: *c.GtkWidget, class: [*:0]const u8, on: bool) void {
    if ((c.gtk_widget_has_css_class(widget, class) != 0) == on) return;
    if (on) c.gtk_widget_add_css_class(widget, class) else c.gtk_widget_remove_css_class(widget, class);
}

pub fn setVisible(widget: *c.GtkWidget, on: bool) void {
    if ((c.gtk_widget_get_visible(widget) != 0) == on) return;
    c.gtk_widget_set_visible(widget, @intFromBool(on));
}

pub fn pointIn(widget: *c.GtkWidget, p: [2]f64, target: *c.GtkWidget) ?[2]f64 {
    const from = c.graphene_point_t{ .x = @floatCast(p[0]), .y = @floatCast(p[1]) };
    var to: c.graphene_point_t = undefined;
    return if (c.gtk_widget_compute_point(widget, target, &from, &to) == 0) null else .{ to.x, to.y };
}

pub fn setText(widget: *c.GtkWidget, text: []const u8) void {
    var buf: [512]u8 = undefined;
    const n = @min(text.len, buf.len - 1);
    if (std.mem.eql(u8, std.mem.span(c.gtk_label_get_text(@ptrCast(widget))), text[0..n])) return;
    @memcpy(buf[0..n], text[0..n]);
    buf[n] = 0;
    c.gtk_label_set_text(@ptrCast(widget), &buf);
}

pub fn label(text: []const u8, class: [*:0]const u8, chars: c_int) *c.GtkWidget {
    const l = c.gtk_label_new("").?;
    setText(l, text);
    c.gtk_widget_add_css_class(l, class);
    c.gtk_label_set_xalign(@ptrCast(l), 0);
    if (chars > 0) {
        c.gtk_label_set_ellipsize(@ptrCast(l), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_max_width_chars(@ptrCast(l), chars);
    }
    return l;
}

pub fn flatButton(icon: [:0]const u8, tooltip: ?[:0]const u8) *c.GtkWidget {
    const button = c.gtk_button_new_from_icon_name(icon.ptr).?;
    c.gtk_widget_add_css_class(button, "flat");
    c.gtk_widget_set_focus_on_click(button, 0);
    if (tooltip) |text| c.gtk_widget_set_tooltip_text(button, text.ptr);
    return button;
}

pub fn animationsOn() bool {
    var on: c.gboolean = 1;
    var reduced: c.GtkReducedMotion = c.GTK_REDUCED_MOTION_NO_PREFERENCE;
    c.g_object_get(@ptrCast(c.gtk_settings_get_default()), "gtk-enable-animations", &on, "gtk-interface-reduced-motion", &reduced, @as(?*anyopaque, null));
    return on != 0 and reduced != c.GTK_REDUCED_MOTION_REDUCE;
}

pub fn editableText(editable: anytype) []const u8 {
    return std.mem.span(c.gtk_editable_get_text(@ptrCast(@alignCast(editable))));
}

pub fn setIcon(image: *c.GtkWidget, name: [:0]const u8) void {
    const now = c.gtk_image_get_icon_name(@ptrCast(image));
    if (now != null and std.mem.eql(u8, std.mem.span(now), name)) return;
    if (name.len == 0) {
        if (now != null) c.gtk_image_clear(@ptrCast(image));
        return;
    }
    c.gtk_image_set_from_icon_name(@ptrCast(image), name.ptr);
}

pub fn reveal(widget: *c.GtkWidget) void {
    if (c.gtk_widget_get_height(widget) > 0) return scrollIntoView(widget);
    _ = c.gtk_widget_add_tick_callback(widget, &revealWhenSized, null, null);
}

fn revealWhenSized(widget: [*c]c.GtkWidget, _: ?*c.GdkFrameClock, _: ?*anyopaque) callconv(.c) c.gboolean {
    if (c.gtk_widget_get_height(widget) == 0) return 1;
    scrollIntoView(widget);
    return 0;
}

fn scrollIntoView(widget: *c.GtkWidget) void {
    const viewport = c.gtk_widget_get_ancestor(widget, c.gtk_viewport_get_type()) orelse return;
    const content = c.gtk_viewport_get_child(@ptrCast(viewport)) orelse return;
    var bounds: c.graphene_rect_t = undefined;
    var whole: c.graphene_rect_t = undefined;
    if (c.gtk_widget_compute_bounds(widget, content, &bounds) == 0 or c.gtk_widget_compute_bounds(content, content, &whole) == 0) return;
    const x = bounds.origin.x - whole.origin.x;
    const y = bounds.origin.y - whole.origin.y;
    c.gtk_adjustment_clamp_page(c.gtk_scrollable_get_hadjustment(@ptrCast(viewport)), x, x + bounds.size.width);
    c.gtk_adjustment_clamp_page(c.gtk_scrollable_get_vadjustment(@ptrCast(viewport)), y, y + bounds.size.height);
}

pub fn seat(box: *c.GtkWidget, revealer: *c.GtkWidget, before: ?*c.GtkWidget) void {
    var after = before;
    while (if (after) |held| c.gtk_widget_get_next_sibling(held) else c.gtk_widget_get_first_child(box)) |next| : (after = next) if (next == revealer or c.gtk_revealer_get_reveal_child(@ptrCast(next)) != 0) break;
    c.gtk_box_reorder_child_after(@ptrCast(box), revealer, after);
}

pub fn dayTime(at_s: i64, now_s: i64) ?[*:0]u8 {
    const at = c.g_date_time_new_from_unix_local(at_s) orelse return null;
    defer c.g_date_time_unref(at);
    const now = c.g_date_time_new_from_unix_local(now_s) orelse return null;
    defer c.g_date_time_unref(now);
    const today = c.g_date_time_get_year(at) == c.g_date_time_get_year(now) and c.g_date_time_get_day_of_year(at) == c.g_date_time_get_day_of_year(now);
    return c.g_date_time_format(at, if (today) "%R" else "%-e %b, %R");
}

pub fn bytesContent(raw: []const u8) *c.GdkContentProvider {
    const held = c.g_bytes_new(raw.ptr, raw.len);
    defer c.g_bytes_unref(held);
    return c.gdk_content_provider_new_typed(c.g_bytes_get_type(), held).?;
}

pub fn bytesOf(value: *const c.GValue) ?[]const u8 {
    if (c.g_type_check_value_holds(value, c.g_bytes_get_type()) == 0) return null;
    const held: *c.GBytes = @ptrCast(@alignCast(c.g_value_get_boxed(value) orelse return null));
    var n: usize = 0;
    const raw: [*]const u8 = @ptrCast(c.g_bytes_get_data(held, &n) orelse return null);
    return raw[0..n];
}

pub fn stopSource(id: *c.guint) void {
    if (id.* != 0) _ = c.g_source_remove(id.*);
    id.* = 0;
}

pub fn connect(instance: anytype, signal: [*:0]const u8, handler: anytype, data: ?*anyopaque) void {
    _ = c.g_signal_connect_data(@ptrCast(instance), signal, @ptrCast(handler), data, null, 0);
}

pub fn bind(comptime T: type, comptime method: fn (*T) void) *const fn (*anyopaque, ?*anyopaque) callconv(.c) void {
    return @ptrCast(&struct {
        fn call(_: *anyopaque, data: ?*anyopaque) callconv(.c) void {
            const self: *T = @ptrCast(@alignCast(data));
            method(self);
        }
    }.call);
}

pub fn bind3(comptime T: type, comptime method: fn (*T) void) *const fn (*c.GObject, ?*c.GParamSpec, ?*anyopaque) callconv(.c) void {
    return @ptrCast(&struct {
        fn call(_: *c.GObject, _: ?*c.GParamSpec, data: ?*anyopaque) callconv(.c) void {
            const self: *T = @ptrCast(@alignCast(data));
            method(self);
        }
    }.call);
}

/// Runs `work(input)` on GLib's worker threads, in one GTask, and answers
/// `done(ctx, output)` on the main loop, where it was called, as
/// child.run answers a process. The output goes back by
/// g_task_return_pointer with `free` as its destroy: once `cancel` is
/// cancelled nothing answers, and GLib frees the output with the task. It
/// owns no thread or queue; false when it couldn't start.
pub fn inThread(comptime In: type, comptime Out: type, input: In, work: *const fn (In) Out, free: *const fn (Out) void, cancel: ?*c.GCancellable, done: *const fn (?*anyopaque, Out) void, ctx: ?*anyopaque) bool {
    const Job = struct {
        input: In,
        work: *const fn (In) Out,
        done: *const fn (?*anyopaque, Out) void,
        ctx: ?*anyopaque,
        /// The task's result: the output, and how to free it unanswered.
        result: *Result,

        const Result = struct { output: Out = undefined, free: *const fn (Out) void };

        fn run(task: ?*c.GTask, _: c.gpointer, data: c.gpointer, _: [*c]c.GCancellable) callconv(.c) void {
            const job: *@This() = @ptrCast(@alignCast(data));
            job.result.output = job.work(job.input);
            c.g_task_return_pointer(task, job.result, &unanswered);
        }

        fn unanswered(data: c.gpointer) callconv(.c) void {
            const result: *Result = @ptrCast(@alignCast(data));
            result.free(result.output);
            std.heap.c_allocator.destroy(result);
        }

        fn answered(_: [*c]c.GObject, res: ?*c.GAsyncResult, data: c.gpointer) callconv(.c) void {
            const job: *@This() = @ptrCast(@alignCast(data));
            defer std.heap.c_allocator.destroy(job);
            const result: *Result = @ptrCast(@alignCast(c.g_task_propagate_pointer(@ptrCast(res), null) orelse return));
            defer std.heap.c_allocator.destroy(result);
            job.done(job.ctx, result.output);
        }
    };
    const result = std.heap.c_allocator.create(Job.Result) catch return false;
    result.* = .{ .free = free };
    const job = std.heap.c_allocator.create(Job) catch {
        std.heap.c_allocator.destroy(result);
        return false;
    };
    job.* = .{ .input = input, .work = work, .done = done, .ctx = ctx, .result = result };
    const task = c.g_task_new(null, cancel, &Job.answered, job);
    c.g_task_set_task_data(task, job, null);
    c.g_task_run_in_thread(task, &Job.run);
    c.g_object_unref(task);
    return true;
}

test "a task's output comes back on the main loop, and a cancelled task's is freed with no answer" {
    const t = std.testing;
    const spinUntil = @import("test_pointer.zig").spinUntil;
    const Task = struct {
        var freed: std.atomic.Value(bool) = .init(false);
        var got: ?[]u8 = null;

        fn work(n: usize) []u8 {
            return t.allocator.alloc(u8, n) catch &.{};
        }
        fn free(out: []u8) void {
            t.allocator.free(out);
            freed.store(true, .release);
            // GLib may free it on its worker thread: the loop looks again.
            c.g_main_context_wakeup(null);
        }
        fn done(_: ?*anyopaque, out: []u8) void {
            got = out;
        }
        fn answered(_: void) bool {
            return got != null;
        }
        fn gone(_: void) bool {
            return freed.load(.acquire);
        }
    };
    try t.expect(inThread(usize, []u8, 3, Task.work, Task.free, null, Task.done, null));
    try spinUntil({}, Task.answered);
    try t.expectEqual(@as(usize, 3), Task.got.?.len);
    t.allocator.free(Task.got.?);
    Task.got = null;
    // Cancelled before it starts, it still runs: its output is GLib's to free.
    const cancel = c.g_cancellable_new().?;
    defer c.g_object_unref(cancel);
    c.g_cancellable_cancel(cancel);
    try t.expect(inThread(usize, []u8, 5, Task.work, Task.free, cancel, Task.done, null));
    try spinUntil({}, Task.gone);
    try t.expect(Task.got == null);
}

pub fn z(buf: []u8, text: []const u8) [*:0]const u8 {
    const out = std.fmt.bufPrintSentinel(buf, "{s}", .{text}, 0) catch return "";
    return out.ptr;
}

/// `text` escaped for toolkit markup, in GLib's memory; free it with
/// `freeEscaped`. The whole escaped text, for a caller formatting it.
pub fn escapedRaw(text: []const u8) [*:0]u8 {
    return c.g_markup_escape_text(text.ptr, @intCast(text.len));
}

pub fn freeEscaped(text: [*:0]u8) void {
    c.g_free(text);
}

pub fn escaped(buf: []u8, text: []const u8) [:0]const u8 {
    const out = escapedRaw(text);
    defer freeEscaped(out);
    return std.fmt.bufPrintSentinel(buf, "{s}", .{std.mem.span(out)}, 0) catch "";
}

pub fn escapedAlloc(a: std.mem.Allocator, text: []const u8) ?[:0]const u8 {
    const out = escapedRaw(text);
    defer freeEscaped(out);
    return a.dupeSentinel(u8, std.mem.span(out), 0) catch null;
}

pub fn rowOf(widget: *c.GtkWidget) ?*c.GtkListBoxRow {
    const row = c.gtk_widget_get_ancestor(widget, c.gtk_list_box_row_get_type()) orelse return null;
    return @ptrCast(@alignCast(row));
}

pub fn rowIndex(widget: *c.GtkWidget) ?usize {
    const row = rowOf(widget) orelse return null;
    const index = c.gtk_list_box_row_get_index(row);
    return if (index < 0) null else @intCast(index);
}

pub fn fingerprint(parts: anytype) u64 {
    var hash = std.hash.Wyhash.init(0);
    std.hash.autoHashStrat(&hash, parts, .DeepRecursive);
    return hash.final();
}
