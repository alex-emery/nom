//! A real pointer for the GTK window tests: the private compositor's virtual pointer.
//! A motion controller's contains-pointer is GTK's own word for whether the
//! pointer is over its widget, and only a real crossing sets it; a click that
//! goes through GTK's gesture arbitration needs a real press, which an emitted
//! "clicked" skips. So a test moves the virtual pointer onto the widget (the
//! rig's pointer helper, which the headless display launcher builds into its
//! private root) and waits on the state it expects to change: hover waits
//! for the widget to be still and hovered, which a press needs, and click
//! presses after it. It runs on the launcher's private compositor only.
const std = @import("std");
const os = @import("../os.zig");
const c = @import("gobject.zig").c;
const display_guard = @import("test_display_guard.zig");

/// A helper run as the test's child: it says a first line, READY or the
/// port it listens on, then answers each line written to it with one, and
/// ends when its input closes.
pub const Helper = struct {
    process: *c.GSubprocess,
    input: *c.GOutputStream,
    output: *c.GDataInputStream,

    /// Starts argv, found on PATH, and reads its first line into `first`.
    pub fn start(argv: [*:null]const ?[*:0]const u8, first: []u8) !struct { Helper, []const u8 } {
        var err: ?*c.GError = null;
        const process = c.g_subprocess_newv(@ptrCast(argv), c.G_SUBPROCESS_FLAGS_STDIN_PIPE | c.G_SUBPROCESS_FLAGS_STDOUT_PIPE, &err) orelse {
            if (err) |held| c.g_error_free(held);
            return error.TestHelperSpawn;
        };
        const self = Helper{
            .process = process,
            .input = c.g_subprocess_get_stdin_pipe(process).?,
            .output = c.g_data_input_stream_new(c.g_subprocess_get_stdout_pipe(process)).?,
        };
        errdefer self.stop();
        return .{ self, try self.readLine(first) };
    }

    /// Starts the helper the launcher builds into its private root and
    /// names in `env`, once it says READY.
    pub fn launched(env: [:0]const u8) !Helper {
        try display_guard.requireOwnedDisplay();
        const path = os.getenv(env) orelse return error.TestNoHelper;
        const argv = [_:null]?[*:0]const u8{path};
        var first: [8]u8 = undefined;
        const self, const said = try start(&argv, &first);
        errdefer self.stop();
        if (!std.mem.eql(u8, said, "READY")) return error.TestHelperReply;
        return self;
    }

    /// Closes the helper's input, which ends it, and reaps it.
    pub fn stop(self: Helper) void {
        var err: ?*c.GError = null;
        _ = c.g_output_stream_close(self.input, null, &err);
        if (err) |held| c.g_error_free(held);
        err = null;
        _ = c.g_subprocess_wait(self.process, null, &err);
        if (err) |held| c.g_error_free(held);
        c.g_object_unref(self.output);
        c.g_object_unref(self.process);
    }

    /// Writes `line` and waits for the helper's answer: `want`, or any
    /// line that isn't empty when null.
    pub fn say(self: Helper, line: []const u8, want: ?[]const u8) !void {
        var buf: [64]u8 = undefined;
        const got = try self.ask(line, &buf);
        const ok = if (want) |held| std.mem.eql(u8, got, held) else got.len > 0;
        if (!ok) return error.TestHelperReply;
    }

    pub fn ask(self: Helper, line: []const u8, buf: []u8) ![]const u8 {
        var err: ?*c.GError = null;
        var written: usize = 0;
        if (c.g_output_stream_write_all(self.input, line.ptr, line.len, &written, null, &err) == 0) {
            if (err) |held| c.g_error_free(held);
            return error.TestHelperWrite;
        }
        return self.readLine(buf);
    }

    fn readLine(self: Helper, buf: []u8) ![]const u8 {
        var err: ?*c.GError = null;
        var len: usize = 0;
        const got = c.g_data_input_stream_read_line(self.output, &len, null, &err) orelse {
            if (err) |held| c.g_error_free(held);
            return error.TestHelperRead;
        };
        defer c.g_free(got);
        if (len > buf.len) return error.TestHelperReply;
        @memcpy(buf[0..len], got[0..len]);
        return buf[0..len];
    }
};

pub const Pointer = struct {
    helper: Helper,
    window: *c.GtkWidget,
    /// The window's top left on the output and the output's size, read
    /// from sway's tree at start: a floating window keeps its place.
    x: f64,
    y: f64,
    output_width: u32,
    output_height: u32,

    /// Starts the launcher's pointer helper on the private compositor,
    /// for `window`, which must be presented.
    pub fn start(window: *c.GtkWidget) !Pointer {
        try display_guard.requireOwnedDisplay();
        const socket = os.getenv("SWAYSOCK") orelse return error.TestNoSwaySocket;
        const place = try windowPlace(std.mem.span(socket), window);
        return .{
            .helper = try Helper.launched("NOM_GUI_TEST_POINTER"),
            .window = window,
            .x = place.x,
            .y = place.y,
            .output_width = place.width,
            .output_height = place.height,
        };
    }

    /// Parks the pointer off the window, so the next test's window does
    /// not map under it (a resting pointer hovers whatever maps there).
    pub fn stop(self: Pointer) void {
        self.moveOff() catch {};
        self.helper.stop();
    }

    /// Moves the pointer to `widget`'s own point (x, y), as GTK computes
    /// it against the window. A widget on a popover's surface has no such
    /// point; a test that means to press one uses `click`, which resolves
    /// the surface.
    pub fn moveTo(self: Pointer, widget: *c.GtkWidget, x: f32, y: f32) !void {
        var at: c.graphene_point_t = undefined;
        const from = c.graphene_point_t{ .x = x, .y = y };
        if (c.gtk_widget_compute_point(widget, self.window, &from, &at) == 0) return error.TestPointerNoPoint;
        try self.sendTo(at.x, at.y);
    }

    /// Moves the pointer to a point in the window's coordinates.
    fn sendTo(self: Pointer, x: f64, y: f64) !void {
        try self.moveAbs(@intFromFloat(@round(self.x + x)), @intFromFloat(@round(self.y + y)));
    }

    /// Moves the pointer to a point on the output.
    fn moveAbs(self: Pointer, x: u32, y: u32) !void {
        var buffer: [96]u8 = undefined;
        try self.send(try std.fmt.bufPrint(&buffer, "move {d} {d} {d} {d}\n", .{ x, y, self.output_width, self.output_height }));
    }

    pub fn send(self: Pointer, line: []const u8) !void {
        try self.helper.say(line, "ok");
    }

    /// Presses the left button where the pointer rests: a real press,
    /// whose serial a popup's grab can take. A test fences on what the
    /// press does before it releases.
    pub fn press(self: Pointer) !void {
        try self.button(0x110, 1);
    }

    pub fn release(self: Pointer) !void {
        try self.button(0x110, 0);
    }

    fn button(self: Pointer, code: u32, state: u32) !void {
        var buffer: [32]u8 = undefined;
        try self.send(try std.fmt.bufPrint(&buffer, "button {d} {d}\n", .{ code, state }));
    }

    /// Turns the wheel `detents` notches where the pointer rests,
    /// positive down.
    pub fn wheel(self: Pointer, detents: i32) !void {
        var buffer: [32]u8 = undefined;
        try self.send(try std.fmt.bufPrint(&buffer, "wheel {d}\n", .{detents}));
    }

    pub fn finger(self: Pointer, pixels: f64) !void {
        var buffer: [32]u8 = undefined;
        try self.send(try std.fmt.bufPrint(&buffer, "finger {d}\n", .{pixels}));
    }

    pub fn lift(self: Pointer) !void {
        try self.send("lift\n");
    }

    /// Moves the pointer off the window, just above its top left
    /// corner: no widget of it holds the pointer then.
    pub fn moveOff(self: Pointer) !void {
        try self.moveAbs(@intFromFloat(@max(0, self.x - 10)), @intFromFloat(@max(0, self.y - 10)));
    }

    /// A real click on `widget`: hovers it, then presses it for real.
    /// A button is fenced on its pressed state before the release.
    pub fn click(self: Pointer, widget: *c.GtkWidget) !void {
        try self.hover(widget);
        // Hover can restyle a row and move the target under the pointer.
        try self.steadyOn(widget);
        try self.press();
        if (c.g_type_check_instance_is_a(@ptrCast(@alignCast(widget)), c.gtk_button_get_type()) != 0)
            try spinUntil(Flag{ .widget = widget, .flag = c.GTK_STATE_FLAG_ACTIVE }, Flag.reached);
        try self.release();
    }

    pub fn rightClick(self: Pointer, widget: *c.GtkWidget) !void {
        try self.steadyOn(widget);
        try self.button(0x111, 1);
        try self.button(0x111, 0);
    }

    /// Moves onto `widget` once it is laid out and still, and waits for
    /// GTK to show it hovered: a press before that is lost. A drag presses
    /// after it.
    pub fn hover(self: Pointer, widget: *c.GtkWidget) !void {
        try self.steadyOn(widget);
        try spinUntil(Flag{ .widget = widget, .flag = c.GTK_STATE_FLAG_PRELIGHT }, Flag.reached);
    }

    pub fn moveOnto(self: Pointer, widget: *c.GtkWidget) !void {
        const width: f32 = @floatFromInt(c.gtk_widget_get_width(widget));
        const height: f32 = @floatFromInt(c.gtk_widget_get_height(widget));
        try self.moveTo(widget, @floor(width / 2), @floor(height / 2));
    }

    /// Moves the pointer to `widget`'s centre, resolving a popover's
    /// surface, once the centre has kept its place for two frames: a page
    /// whose text just changed moves its buttons at the next layout, and a
    /// pointer aimed before that misses.
    pub fn steadyOn(self: Pointer, widget: *c.GtkWidget) !void {
        const Steady = struct {
            pointer: *const Pointer,
            widget: *c.GtkWidget,
            x: f64 = 0,
            y: f64 = 0,
            since: i64 = -1,
            fn reached(s: *@This()) bool {
                if (c.gtk_widget_get_mapped(s.widget) == 0) return false;
                if (c.gtk_widget_get_width(s.widget) <= 0 or c.gtk_widget_get_height(s.widget) <= 0) return false;
                const width: f32 = @floatFromInt(c.gtk_widget_get_width(s.widget));
                const height: f32 = @floatFromInt(c.gtk_widget_get_height(s.widget));
                const at = pointInWindow(s.pointer.window, s.widget, @floor(width / 2), @floor(height / 2)) catch return false;
                const frame = c.gdk_frame_clock_get_frame_counter(c.gtk_widget_get_frame_clock(s.widget) orelse return false);
                if (s.since < 0 or at[0] != s.x or at[1] != s.y) {
                    s.x = at[0];
                    s.y = at[1];
                    s.since = frame;
                    return false;
                }
                return frame - s.since >= 2;
            }
        };
        // A tick keeps the frame clock running while nothing redraws.
        const tick = c.gtk_widget_add_tick_callback(widget, @ptrCast(&keepTicking), null, null);
        defer c.gtk_widget_remove_tick_callback(widget, tick);
        var steady: Steady = .{ .pointer = &self, .widget = widget };
        try spinUntil(&steady, Steady.reached);
        try self.sendTo(steady.x, steady.y);
    }
};

pub fn keepTicking(_: *c.GtkWidget, _: *c.GdkFrameClock, _: ?*anyopaque) callconv(.c) c.gboolean {
    return 1;
}

pub const Flag = struct {
    widget: *c.GtkWidget,
    flag: c_uint,
    pub fn reached(s: Flag) bool {
        return c.gtk_widget_get_state_flags(s.widget) & s.flag != 0;
    }
};

pub fn dragSource(widget: *c.GtkWidget) ?*c.GtkDragSource {
    const list = c.gtk_widget_observe_controllers(widget);
    defer c.g_object_unref(list);
    var i: c.guint = 0;
    while (i < c.g_list_model_get_n_items(list)) : (i += 1) {
        const item = c.g_list_model_get_item(list, i);
        defer c.g_object_unref(item);
        if (c.g_type_check_instance_is_a(@ptrCast(@alignCast(item)), c.gtk_drag_source_get_type()) != 0) return @ptrCast(@alignCast(item));
    }
    return null;
}

/// `widget`'s drag source has armed for a drag: GTK 4.24's starts none until
/// its MIN_TIME_TO_DND timeout, 100 ms from the press, has fired. The timeout
/// holds the source as its data, so it has fired once the main context holds
/// no source for it.
pub fn dragArmed(widget: *c.GtkWidget) bool {
    return c.g_main_context_find_source_by_user_data(null, dragSource(widget) orelse return false) == null;
}

pub fn dragging(widget: *c.GtkWidget) bool {
    return c.gtk_drag_source_get_drag(dragSource(widget) orelse return false) != null;
}

/// The compositor has told `widget`'s drag that the drop target under the
/// pointer takes it as a move: a release before that drops nothing.
pub fn movable(widget: *c.GtkWidget) bool {
    return takenAs(widget, c.GDK_ACTION_MOVE);
}

pub fn copyable(widget: *c.GtkWidget) bool {
    return takenAs(widget, c.GDK_ACTION_COPY);
}

pub fn untaken(widget: *c.GtkWidget) bool {
    return takenAs(widget, 0);
}

fn takenAs(widget: *c.GtkWidget, action: c.GdkDragAction) bool {
    const drag = c.gtk_drag_source_get_drag(dragSource(widget) orelse return false) orelse return false;
    return c.gdk_drag_get_selected_action(drag) == action;
}

/// `widget`'s point (x, y) in the window's coordinates, resolving the
/// surface the widget's native lives on (a popover's is its own) to the
/// window's surface.
pub fn pointInWindow(window: *c.GtkWidget, widget: *c.GtkWidget, x: f32, y: f32) ![2]f64 {
    const native: *c.GtkWidget = @ptrCast(@alignCast(c.gtk_widget_get_native(widget) orelse return error.TestNoNative));
    const from = c.graphene_point_t{ .x = x, .y = y };
    var p: c.graphene_point_t = undefined;
    if (native == window) {
        if (c.gtk_widget_compute_point(widget, window, &from, &p) == 0) return error.TestNoPoint;
        return .{ p.x, p.y };
    }
    if (c.gtk_widget_compute_point(widget, native, &from, &p) == 0) return error.TestNoPoint;
    var nx: f64 = 0;
    var ny: f64 = 0;
    var wx: f64 = 0;
    var wy: f64 = 0;
    c.gtk_native_get_surface_transform(@ptrCast(native), &nx, &ny);
    c.gtk_native_get_surface_transform(@ptrCast(window), &wx, &wy);
    var ax = nx + p.x - wx;
    var ay = ny + p.y - wy;
    var surface = c.gtk_native_get_surface(@ptrCast(native)) orelse return error.TestNoSurface;
    while (c.g_type_check_instance_is_a(@ptrCast(@alignCast(surface)), c.gdk_popup_get_type()) != 0) {
        ax += @floatFromInt(c.gdk_popup_get_position_x(@ptrCast(surface)));
        ay += @floatFromInt(c.gdk_popup_get_position_y(@ptrCast(surface)));
        surface = c.gdk_popup_get_parent(@ptrCast(surface)) orelse break;
    }
    return .{ ax, ay };
}

const Place = struct { x: f64, y: f64, width: u32, height: u32 };

/// The window's place on the output, and the output's size, from sway's
/// own IPC. The window wears a title of its own for the read, for the
/// process may hold more than one window of any size (a fixture's
/// dialogs, an earlier test's window sway has not yet dropped); the read
/// polls sway's tree, which has no notify for this process, until the
/// title arrives, bounded only against a hang, then gives the window its
/// title back.
fn windowPlace(socket: []const u8, window: *c.GtkWidget) !Place {
    const gtk_window: *c.GtkWindow = @ptrCast(window);
    const saved = c.g_strdup(c.gtk_window_get_title(gtk_window));
    defer c.g_free(saved);
    defer c.gtk_window_set_title(gtk_window, saved);
    tag_serial += 1;
    var tag_buffer: [64]u8 = undefined;
    const tag = try std.mem.printSentinel(&tag_buffer, "nom-test-pointer-{d}-{d}", .{ std.c.getpid(), tag_serial }, 0);
    c.gtk_window_set_title(gtk_window, tag.ptr);
    var hung = false;
    const deadline = c.g_timeout_add_full(c.G_PRIORITY_DEFAULT, 5000, @ptrCast(&onFlag), &hung, null);
    defer if (!hung) {
        _ = c.g_source_remove(deadline);
    };
    while (true) {
        if (try placeNamed(socket, tag)) |place| return place;
        if (hung) return error.TestPointerWindowUntitled;
        var tick = false;
        _ = c.g_timeout_add_full(c.G_PRIORITY_DEFAULT, 10, @ptrCast(&onFlag), &tick, null);
        while (!tick and !hung) _ = c.g_main_context_iteration(null, 1);
    }
}

var tag_serial: u32 = 0;

fn onFlag(data: ?*anyopaque) callconv(.c) c.gboolean {
    const flag: *bool = @ptrCast(@alignCast(data.?));
    flag.* = true;
    return 0;
}

/// The place of the one node titled `tag`, or null while sway's tree
/// has none.
fn placeNamed(socket: []const u8, tag: []const u8) !?Place {
    var tree_buffer: [64 * 1024]u8 = undefined;
    const tree = try swaymsg(socket, "get_tree", null, &tree_buffer);
    var outputs_buffer: [16 * 1024]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tree_value = try std.json.parseFromSliceLeaky(std.json.Value, a, tree, .{});
    var found: ?std.json.Value = null;
    var count: usize = 0;
    findNamed(tree_value, tag, &found, &count);
    if (count == 0) return null;
    if (count != 1) return error.TestPointerWindowCount;
    const rect = found.?.object.get("rect") orelse return error.TestPointerTree;
    const output_rect = (try soleOutput(socket, a, &outputs_buffer)).get("rect") orelse return error.TestPointerTree;
    return .{
        .x = @floatFromInt(rect.object.get("x").?.integer - output_rect.object.get("x").?.integer),
        .y = @floatFromInt(rect.object.get("y").?.integer - output_rect.object.get("y").?.integer),
        .width = @intCast(output_rect.object.get("width").?.integer),
        .height = @intCast(output_rect.object.get("height").?.integer),
    };
}

fn findNamed(node: std.json.Value, tag: []const u8, found: *?std.json.Value, count: *usize) void {
    if (node != .object) return;
    if (node.object.get("name")) |held| {
        if (held == .string and std.mem.eql(u8, held.string, tag)) {
            found.* = node;
            count.* += 1;
        }
    }
    for ([_][]const u8{ "nodes", "floating_nodes" }) |name| {
        const children = node.object.get(name) orelse continue;
        if (children != .array) continue;
        for (children.array.items) |child| findNamed(child, tag, found, count);
    }
}

/// Tiles the window sway has focused, or floats it again, as a person's
/// tiling would: GTK then reads the tiled states sway gives it.
pub fn tile(on: bool) !void {
    try sway(if (on) "floating disable" else "floating enable");
}

pub fn leaveWorkspace(on: bool) !void {
    try sway(if (on) "workspace elsewhere" else "workspace back_and_forth");
}

fn sway(command: [*:0]const u8) !void {
    const socket = os.getenv("SWAYSOCK") orelse return error.TestNoSwaySocket;
    var buffer: [1024]u8 = undefined;
    _ = try swaymsg(std.mem.span(socket), "command", command, &buffer);
}

fn soleOutput(socket: []const u8, a: std.mem.Allocator, buffer: []u8) !std.json.ObjectMap {
    const outputs = try swaymsg(socket, "get_outputs", null, buffer);
    const list = (try std.json.parseFromSliceLeaky(std.json.Value, a, outputs, .{})).array.items;
    if (list.len != 1) return error.TestPointerOutputCount;
    return list[0].object;
}

pub fn setOutputScale(scale: u8) !void {
    try display_guard.requireOwnedDisplay();
    var command_buffer: [32]u8 = undefined;
    try sway(try std.fmt.bufPrintSentinel(&command_buffer, "output * scale {d}", .{scale}, 0));
}

pub fn setOutputRate(hz: u32) !void {
    try display_guard.requireOwnedDisplay();
    const socket = std.mem.span(os.getenv("SWAYSOCK") orelse return error.TestNoSwaySocket);
    var outputs_buffer: [16 * 1024]u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const output = try soleOutput(socket, arena.allocator(), &outputs_buffer);
    const rect = (output.get("rect") orelse return error.TestPointerTree).object;
    var command_buffer: [128]u8 = undefined;
    const command = try std.fmt.bufPrintSentinel(&command_buffer, "output {s} resolution {d}x{d}@{d}Hz", .{ output.get("name").?.string, rect.get("width").?.integer, rect.get("height").?.integer, hz }, 0);
    var reply_buffer: [1024]u8 = undefined;
    _ = try swaymsg(socket, "command", command.ptr, &reply_buffer);
}

/// sway's reply to a message of `kind`, with `command` as its payload when
/// it has one.
fn swaymsg(socket: []const u8, kind: [:0]const u8, command: ?[*:0]const u8, buffer: []u8) ![]const u8 {
    var socket_buffer: [512]u8 = undefined;
    const socket_z = try std.mem.printSentinel(&socket_buffer, "{s}", .{socket}, 0);
    const argv = [_:null]?[*:0]const u8{ "swaymsg", "-s", socket_z.ptr, "-r", "-t", kind.ptr, command, null };
    var out: [*c]u8 = null;
    var status: c_int = 0;
    var err: ?*c.GError = null;
    if (c.g_spawn_sync(null, @ptrCast(@constCast(&argv)), null, c.G_SPAWN_SEARCH_PATH | c.G_SPAWN_STDERR_TO_DEV_NULL, null, null, &out, null, &status, &err) == 0) {
        if (err) |held| c.g_error_free(held);
        return error.TestSwaymsg;
    }
    defer c.g_free(out);
    if (status != 0) return error.TestSwaymsg;
    const text = std.mem.span(out);
    if (text.len > buffer.len) return error.TestSwaymsgTooLong;
    @memcpy(buffer[0..text.len], text);
    return buffer[0..text.len];
}

/// Spins the default main context until `reached(state)` holds: the fence is
/// the state the test names, never a timer. The one timer is a bound against
/// a hang, which fails the test.
pub fn spinUntil(state: anytype, comptime reached: fn (@TypeOf(state)) bool) !void {
    var hung = false;
    const bound = c.g_timeout_add_full(c.G_PRIORITY_DEFAULT, 5000, @ptrCast(&onFlag), &hung, null);
    defer if (!hung) {
        _ = c.g_source_remove(bound);
    };
    while (!reached(state)) {
        if (hung) return error.TestHung;
        _ = c.g_main_context_iteration(null, 1);
    }
}

pub fn spinUntilTimed(state: anytype, comptime reached: fn (@TypeOf(state)) bool) !void {
    const tick = c.g_timeout_add(10, &keep, null);
    defer _ = c.g_source_remove(tick);
    try spinUntil(state, reached);
}

pub fn keep(_: c.gpointer) callconv(.c) c.gboolean {
    return 1;
}

/// Waits for `motion`'s contains-pointer to read `want`: GTK's own word for
/// whether the pointer is over the widget, which only a real crossing sets.
pub fn waitContains(motion: *c.GtkEventController, want: bool) !void {
    const Watch = struct {
        motion: *c.GtkEventController,
        want: bool,

        fn reached(self: @This()) bool {
            return (c.gtk_event_controller_motion_contains_pointer(@ptrCast(self.motion)) != 0) == self.want;
        }
    };
    try spinUntil(Watch{ .motion = motion, .want = want }, Watch.reached);
}
