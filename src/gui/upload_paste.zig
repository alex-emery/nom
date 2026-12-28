//! A paste or a file chooser read for a pane: files or an image to upload, or text to paste.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const os = @import("../os.zig");
pub const Key = struct { host: @import("../desk/store.zig").HostHandle, block: @import("../rex/api.zig").BlockId, drop: bool = false, ahead: ?@import("../rex/api.zig").SessionId = null };
const upload = @import("../rex/upload.zig");
const transfers = @import("../desk/transfers.zig");

pub const Got = union(enum) {
    files: []upload.File,
    text: []u8,
    /// A file that stops the whole drop: nothing is sent, the person is told.
    refused: Refused,
    nothing,
};

pub const Refused = struct { name: []u8, why: transfers.Refusal };

/// A read's answer on the main loop, with the pane it was for, by its host's
/// key: the host may go while the read is out. Nothing answers once the
/// owner's cancellable is cancelled: the owner has gone.
pub const Done = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, Key, Got) void,
};

/// A read in flight, holding the owner's cancellable, and the files GLib's
/// worker checks.
pub const Read = struct {
    alloc: std.mem.Allocator,
    to: Key,
    cancel: *c.GCancellable,
    done: Done,
    files: std.ArrayList(*c.GFile) = .empty,
    got: Got = .nothing,

    fn create(a: std.mem.Allocator, to: Key, cancel: *c.GCancellable, done: Done) ?*Read {
        const r = a.create(Read) catch return null;
        r.* = .{ .alloc = a, .to = to, .cancel = g.ref(cancel), .done = done };
        return r;
    }
};

pub fn paste(a: std.mem.Allocator, clipboard: *c.GdkClipboard, to: Key, cancel: *c.GCancellable, done: Done) void {
    const r = Read.create(a, to, cancel, done) orelse return done.func(done.ctx, to, .nothing);
    const formats = c.gdk_clipboard_get_formats(clipboard);
    if (c.gdk_content_formats_contain_gtype(formats, c.gdk_file_list_get_type()) != 0) {
        c.gdk_clipboard_read_value_async(clipboard, c.gdk_file_list_get_type(), c.G_PRIORITY_DEFAULT, r.cancel, &onFiles, r);
    } else if (c.gdk_content_formats_contain_gtype(formats, c.gdk_texture_get_type()) != 0) {
        c.gdk_clipboard_read_texture_async(clipboard, r.cancel, &onTexture, r);
    } else c.gdk_clipboard_read_text_async(clipboard, r.cancel, &onText, r);
}

/// Reads only text, as a middle click pastes PRIMARY; nothing, with `done`
/// never called, when the clipboard holds no text.
pub fn pasteText(a: std.mem.Allocator, clipboard: *c.GdkClipboard, to: Key, cancel: *c.GCancellable, done: Done) void {
    if (c.gdk_content_formats_contain_gtype(c.gdk_clipboard_get_formats(clipboard), c.G_TYPE_STRING) == 0) return;
    const r = Read.create(a, to, cancel, done) orelse return;
    c.gdk_clipboard_read_text_async(clipboard, r.cancel, &onText, r);
}

pub fn free(a: std.mem.Allocator, got: Got) void {
    switch (got) {
        .files => |files| upload.freeFiles(a, files),
        .text => |text| a.free(text),
        .refused => |r| a.free(r.name),
        .nothing => {},
    }
}

/// The read's answer, or nothing once its owner has gone; either way the
/// read is freed.
fn finish(r: *Read, got: Got) void {
    const a, const to, const done = .{ r.alloc, r.to, r.done };
    const gone = c.g_cancellable_is_cancelled(r.cancel) != 0;
    drop(r);
    if (gone) free(a, got) else done.func(done.ctx, to, got);
}

fn drop(r: *Read) void {
    for (r.files.items) |file| g.unref(file);
    r.files.deinit(r.alloc);
    g.unref(r.cancel);
    r.alloc.destroy(r);
}

fn onFiles(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
    const r: *Read = @ptrCast(@alignCast(data));
    const value = c.gdk_clipboard_read_value_finish(@ptrCast(source), res, null);
    if (value == null) return finish(r, .nothing);
    fromList(r, value);
}

/// The files of a drop, answered through `done` once checked.
pub fn filesOf(a: std.mem.Allocator, value: *const c.GValue, to: Key, cancel: *c.GCancellable, done: Done) void {
    fromList(Read.create(a, to, cancel, done) orelse return done.func(done.ctx, to, .nothing), value);
}

fn fromList(r: *Read, value: *const c.GValue) void {
    const list: ?*c.GdkFileList = @ptrCast(c.g_value_get_boxed(value));
    const head = c.gdk_file_list_get_files(list orelse return finish(r, .nothing));
    defer c.g_slist_free(head);
    var node = head;
    while (node != null) : (node = node.*.next) if (!add(r, @ptrCast(node.*.data))) return finish(r, .nothing);
    check(r);
}

/// The files a file chooser answered, as a drop's are.
pub fn filesOfModel(a: std.mem.Allocator, model: *c.GListModel, to: Key, cancel: *c.GCancellable, done: Done) void {
    const r = Read.create(a, to, cancel, done) orelse return done.func(done.ctx, to, .nothing);
    var i: c_uint = 0;
    while (i < c.g_list_model_get_n_items(model)) : (i += 1) {
        const item = c.g_list_model_get_item(model, i) orelse continue;
        defer g.unref(item);
        if (!add(r, @ptrCast(item))) return finish(r, .nothing);
    }
    check(r);
}

fn add(r: *Read, file: *c.GFile) bool {
    r.files.append(r.alloc, g.ref(file)) catch return false;
    return true;
}

/// One GTask opens and checks the batch's files on GLib's worker.
fn check(r: *Read) void {
    if (!g.inThread(*Read, *Read, r, takeAll, unanswered, r.cancel, checked, null)) finish(r, .nothing);
}

fn takeAll(r: *Read) *Read {
    var out: std.ArrayList(upload.File) = .empty;
    r.got = for (r.files.items) |file| {
        if (take(r.alloc, &out, file, r.to.drop)) |stop| break stop;
    } else collected(r.alloc, &out);
    return r;
}

fn checked(_: ?*anyopaque, r: *Read) void {
    finish(r, r.got);
}

/// A read whose owner went while its files were checked; GLib may free it
/// on its worker.
fn unanswered(r: *Read) void {
    free(r.alloc, r.got);
    drop(r);
}

fn take(a: std.mem.Allocator, out: *std.ArrayList(upload.File), gfile: *c.GFile, drop_on_block: bool) ?Got {
    const path = c.g_file_get_path(gfile);
    defer c.g_free(path);
    var why: transfers.Refusal = if (drop_on_block) .unreadable else .not_regular;
    if (!drop_on_block and out.items.len == upload.max_files) why = .too_many else if (path != null) {
        const read = if (drop_on_block) upload.File.fromTree(a, std.mem.span(path)) else upload.File.fromPath(a, std.mem.span(path));
        if (read) |file| {
            out.append(a, file) catch return abandon(a, out, .nothing);
            return null;
        } else |err| if (err == error.TooLarge) {
            why = .too_large;
        }
    }
    const base = c.g_file_get_basename(gfile);
    defer c.g_free(base);
    const name = a.dupe(u8, if (base != null) std.mem.span(base) else "file") catch return abandon(a, out, .nothing);
    return abandon(a, out, .{ .refused = .{ .name = name, .why = why } });
}

fn collected(a: std.mem.Allocator, out: *std.ArrayList(upload.File)) Got {
    if (out.items.len == 0) return .nothing;
    return .{ .files = out.toOwnedSlice(a) catch return abandon(a, out, .nothing) };
}

fn abandon(a: std.mem.Allocator, out: *std.ArrayList(upload.File), got: Got) Got {
    for (out.items) |*f| f.deinit(a);
    out.deinit(a);
    return got;
}

fn onTexture(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
    const r: *Read = @ptrCast(@alignCast(data));
    const texture = c.gdk_clipboard_read_texture_finish(@ptrCast(source), res, null) orelse return finish(r, .nothing);
    defer g.unref(texture);
    const png = c.gdk_texture_save_to_png_bytes(texture) orelse return finish(r, .nothing);
    defer c.g_bytes_unref(png);
    var n: usize = 0;
    const ptr: [*]const u8 = @ptrCast(c.g_bytes_get_data(png, &n) orelse return finish(r, .nothing));
    const bytes = r.alloc.dupe(u8, ptr[0..n]) catch return finish(r, .nothing);
    var name: [40]u8 = undefined;
    const image = imageName(&name, os.realNow());
    const file = upload.File.fromBytes(r.alloc, image, bytes) catch |err| {
        r.alloc.free(bytes);
        if (err != error.TooLarge) return finish(r, .nothing);
        return finish(r, .{ .refused = .{ .name = r.alloc.dupe(u8, image) catch return finish(r, .nothing), .why = .too_large } });
    };
    const files = r.alloc.alloc(upload.File, 1) catch {
        var f = file;
        f.deinit(r.alloc);
        return finish(r, .nothing);
    };
    files[0] = file;
    finish(r, .{ .files = files });
}

fn onText(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
    const r: *Read = @ptrCast(@alignCast(data));
    const text = c.gdk_clipboard_read_text_finish(@ptrCast(source), res, null);
    if (text == null) return finish(r, .nothing);
    defer c.g_free(text);
    finish(r, .{ .text = r.alloc.dupe(u8, std.mem.span(text)) catch return finish(r, .nothing) });
}

fn imageName(buf: *[40]u8, now_ms: i64) []const u8 {
    const moment = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(0, @divFloor(now_ms, 1000))) };
    const day = moment.getEpochDay().calculateYearDay();
    const md = day.calculateMonthDay();
    const clock = moment.getDaySeconds();
    return std.fmt.bufPrint(buf, "pasted-image-{d:0>4}{d:0>2}{d:0>2}-{d:0>2}{d:0>2}{d:0>2}.png", .{ day.year, md.month.numeric(), md.day_index + 1, clock.getHoursIntoDay(), clock.getMinutesIntoHour(), clock.getSecondsIntoMinute() }) catch unreachable;
}
