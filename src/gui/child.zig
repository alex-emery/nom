//! Building block: A child process.
//! A child process the desk runs without blocking: rex's own command line, its output read once it ends; or a check a cancel also stops with SIGTERM, answered with its exit status and, only at the exit asked for, the start of its stdout. Answered on the main loop; a cancelled run is never answered.
const std = @import("std");
const linux = std.os.linux;
const g = @import("gobject.zig");
const c = g.c;

/// What a child said: whether its output was read, whether it ended with
/// status 0, and each stream's text (valid during the answer only).
pub const Result = struct {
    read: bool,
    exited_ok: bool,
    out: []const u8,
    err: []const u8,
};

pub const Done = *const fn (ctx: ?*anyopaque, result: Result) void;

pub const Job = struct { done: Done, ctx: ?*anyopaque };

pub const Peek = struct { on_exit: u8, bytes: usize };

pub const Exited = *const fn (ctx: ?*anyopaque, status: ?u8, peeked: []const u8) void;

pub const Stoppable = struct {
    done: Exited,
    ctx: ?*anyopaque,
    cancel: *c.GCancellable,
    peek: Peek,
    status: ?u8 = null,
    buf: [64]u8 = undefined,
    len: usize = 0,

    fn answer(job: *Stoppable) void {
        defer alloc.destroy(job);
        job.done(job.ctx, job.status, job.buf[0..job.len]);
    }
};

const alloc = std.heap.c_allocator;

/// Starts argv (null-terminated, found on PATH) and answers `done` with
/// ctx when it ends; false when it couldn't start. Cancelling `cancel`
/// ends the wait and nothing answers: the owner is gone by then.
pub fn run(argv: [*]const ?[*:0]const u8, cancel: ?*c.GCancellable, done: Done, ctx: ?*anyopaque) bool {
    var err: ?*c.GError = null;
    const proc = c.g_subprocess_newv(@ptrCast(argv), c.G_SUBPROCESS_FLAGS_STDOUT_PIPE | c.G_SUBPROCESS_FLAGS_STDERR_PIPE, &err) orelse {
        if (err) |e| c.g_error_free(e);
        return false;
    };
    defer c.g_object_unref(proc);
    const job = alloc.create(Job) catch return false;
    job.* = .{ .done = done, .ctx = ctx };
    c.g_subprocess_communicate_utf8_async(proc, null, cancel, &finished, job);
    return true;
}

fn finished(source: ?*c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
    const job: *Job = @ptrCast(@alignCast(data));
    defer alloc.destroy(job);
    var out: [*c]u8 = null;
    var errs: [*c]u8 = null;
    var err: ?*c.GError = null;
    const read = c.g_subprocess_communicate_utf8_finish(@ptrCast(source), res, &out, &errs, &err) != 0;
    defer {
        if (out != null) c.g_free(out);
        if (errs != null) c.g_free(errs);
    }
    if (err) |e| {
        defer c.g_error_free(e);
        if (c.g_error_matches(e, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return;
    }
    const exited_ok = read and c.g_subprocess_get_successful(@ptrCast(source)) != 0;
    job.done(job.ctx, .{ .read = read, .exited_ok = exited_ok, .out = if (out != null) std.mem.span(out) else "", .err = if (errs != null) std.mem.span(errs) else "" });
}

pub fn runStoppable(argv: [*]const ?[*:0]const u8, cancel: *c.GCancellable, peek: Peek, done: Exited, ctx: ?*anyopaque) bool {
    var err: ?*c.GError = null;
    const proc = c.g_subprocess_newv(@ptrCast(argv), c.G_SUBPROCESS_FLAGS_STDOUT_PIPE | c.G_SUBPROCESS_FLAGS_STDERR_SILENCE, &err) orelse {
        if (err) |e| c.g_error_free(e);
        return false;
    };
    defer c.g_object_unref(proc);
    const job = alloc.create(Stoppable) catch return false;
    job.* = .{ .done = done, .ctx = ctx, .cancel = cancel, .peek = peek };
    _ = c.g_cancellable_connect(cancel, @ptrCast(&terminate), c.g_object_ref(proc), @ptrCast(&c.g_object_unref));
    c.g_subprocess_wait_async(proc, cancel, &exited, job);
    return true;
}

fn terminate(_: *c.GCancellable, proc: *c.GSubprocess) callconv(.c) void {
    c.g_subprocess_send_signal(proc, @backingInt(linux.SIG.TERM));
}

fn exited(source: ?*c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
    const job: *Stoppable = @ptrCast(@alignCast(data));
    const proc: *c.GSubprocess = @ptrCast(source);
    if (c.g_subprocess_wait_finish(proc, res, null) == 0) return alloc.destroy(job);
    if (c.g_subprocess_get_if_exited(proc) != 0) job.status = @intCast(c.g_subprocess_get_exit_status(proc));
    if (job.status != job.peek.on_exit) return job.answer();
    c.g_input_stream_read_all_async(c.g_subprocess_get_stdout_pipe(proc), &job.buf, @min(job.peek.bytes, job.buf.len), c.G_PRIORITY_DEFAULT, job.cancel, &peeked, job);
}

fn peeked(source: ?*c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
    const job: *Stoppable = @ptrCast(@alignCast(data));
    var err: ?*c.GError = null;
    _ = c.g_input_stream_read_all_finish(@ptrCast(source), res, &job.len, &err);
    if (err) |e| {
        defer c.g_error_free(e);
        if (c.g_error_matches(e, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return alloc.destroy(job);
    }
    job.answer();
}
