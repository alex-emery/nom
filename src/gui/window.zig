//! The desk's window: ties the store and place to the widgets, and runs actions, keys and pastes.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const api = @import("../rex/api.zig");
const endpoint = @import("../rex/endpoint.zig");
const store_mod = @import("../desk/store.zig");
const place_mod = @import("../desk/place.zig");
const rows = @import("../desk/rows.zig");
const theme = @import("../desk/theme.zig");
const Sent = @import("../desk/sent.zig").Sent;
const style_mod = @import("style.zig");
const Style = style_mod.Style;
const sidebar_mod = @import("sidebar.zig");
const tab_bar = @import("tab_bar.zig");
const config = @import("../desk/config.zig");
const rex_data = @import("../rex/data.zig");
const keys = @import("../term/keys.zig");
const Pane = @import("../term/pane.zig").Pane;
const terminal_widget = @import("terminal_widget.zig");
const font = @import("font.zig");
const TerminalWidget = terminal_widget.TerminalWidget;
const layout = @import("../desk/layout.zig");
const pointer = @import("../desk/pointer.zig");
const TabArea = @import("tab_area.zig").TabArea;
const pane_header = @import("pane_header.zig");
const actions = @import("../desk/actions.zig");
const keymap = @import("../desk/keymap.zig");
const press = @import("../desk/press.zig");
const pill = @import("pill.zig");
const copy_keys = @import("../desk/copy_keys.zig");
const insert_path = @import("../desk/insert_path.zig");
const InsertPathView = @import("insert_path.zig").InsertPath;
const palette = @import("palette.zig");
const os = @import("../os.zig");
const claim_mod = @import("../desk/claim.zig");
const history = @import("../desk/history.zig");
const clipboard_query = @import("../rex/clipboard_query.zig");
const upload = @import("../rex/upload.zig");
const drops = @import("../desk/drops.zig");
const typeahead = @import("../desk/typeahead.zig");
const upload_paste = @import("upload_paste.zig");
const Lift = @import("lift.zig").Lift;
const status = @import("../desk/status.zig");
const notify = @import("../desk/notify.zig");
const title_mod = @import("../desk/title.zig");
const new_terminal = @import("../desk/new_terminal.zig");
const desktop_notification = @import("desktop_notification.zig");
const sound = @import("sound.zig");
const audio_mod = @import("audio.zig");
const prompts = @import("../desk/prompts.zig");
const integrations = @import("../desk/integrations.zig");
const forward = @import("../rex/forward.zig");
const ssh_tunnel = @import("../rex/ssh_tunnel.zig");
const forwards = @import("../desk/forwards.zig");
const download = @import("../rex/download.zig");
const transfers = @import("../desk/transfers.zig");
const desk_uploads = @import("../desk/uploads.zig");
const UploadsPopover = @import("uploads_popover.zig").UploadsPopover;
const prefs = @import("../desk/prefs.zig");
const kept_mod = @import("../desk/kept.zig");
const save_mod = @import("save.zig");
const modifiers = @import("modifiers.zig");
const stats_overlay = @import("stats_overlay.zig");
const toasts = @import("toasts.zig");
const popover = @import("popover.zig");
const close = @import("../desk/close.zig");
const hover_mod = @import("../desk/hover.zig");
const card_mod = @import("../desk/card.zig");
const hover_card = @import("hover_card.zig");
const desk_toasts = @import("../desk/toasts.zig");
const preview = @import("../desk/preview.zig");
const notice = @import("../desk/notice.zig");
const about = @import("../desk/about.zig");
const iterm = @import("../desk/iterm.zig");
const rex_control = @import("../rex/control.zig");
const failure = @import("../desk/failure.zig");
const links = @import("../desk/links.zig");
const watch = @import("../watch.zig");
const log = @import("../log.zig");
const hosts = @import("../desk/hosts.zig");
const plugins = @import("../desk/plugins.zig");
const wakes_mod = @import("wakes.zig");
const float = @import("../desk/float.zig");
const themes = @import("../desk/themes.zig");
const pane_paint = @import("../desk/pane_paint.zig");
const settings_gui = @import("settings.zig");
const desk_settings = @import("../desk/settings.zig");
const settings_diagnostics = @import("settings_diagnostics.zig");
const health = @import("../desk/health.zig");
const proc = @import("child.zig");
const edit_host = @import("edit_host.zig");
const server_words = @import("../desk/server.zig");
const shortcuts_mod = @import("../desk/shortcuts.zig");
const update_mod = @import("../desk/update.zig");
const release = @import("../release.zig");
const install = @import("../install.zig");
const build_options = @import("build_options");

const float_bounds = [4]f64{ 0.2, 0.15, 0.6, 0.6 };

/// A client.action sent, until its answer: what a failure names, owned.
const ActionCall = struct {
    session: []u8,
    title: []u8,

    fn init(a: std.mem.Allocator, session: []const u8, title: []const u8) error{OutOfMemory}!ActionCall {
        const s = try a.dupe(u8, session);
        errdefer a.free(s);
        return .{ .session = s, .title = try a.dupe(u8, title) };
    }

    fn deinit(self: ActionCall, a: std.mem.Allocator) void {
        a.free(self.session);
        a.free(self.title);
    }
};

const OpenPrompt = struct { host: store_mod.HostHandle, gen: ?u64, p: *prompts.Prompt, due: u64 = 0 };

/// A call whose answer shows a session and tab, waited on by owner until rex
/// answers, then until the view holds what it names. Back and Forward land
/// where rex moved the focus, asserting no tab; a Back keeps where it
/// started.
const Arrival = struct { block: api.BlockId, alone: bool = false };
const Script = struct {
    host: store_mod.HostHandle,
    asked: union(enum) { perform: prompts.Perform, queued: struct { act: prompts.Queued, boxed: bool, follows: bool } },
    view: ?u64 = null,

    fn reads(self: *const Script) ?actions.Action {
        const r = switch (self.asked) {
            .queued => |q| prompts.resolve(q.act.name, q.act.args),
            .perform => |p| if (p.block_id == null) prompts.resolve(p.action, .of(p.args)) else null,
        } orelse return null;
        return if (actions.readsView(r.action)) r.action else null;
    }
};
const Follow = struct { host: store_mod.HostHandle, owner: ?store_mod.Owner = null, session: ?api.SessionId = null, window: ?api.WindowId = null, arrival: ?Arrival = null, nav: enum { none, back, forward } = .none, from: ?history.Stop = null, picked: bool, block: ?api.BlockId = null, revision: ?u64 = null, until_ns: u64 = 0, open: bool = false, left: bool = false };

const Here = struct {
    h: *store_mod.Host,
    s: api.SessionId,
    v: *const api.View,
    w: api.WindowId,
    win: *const api.Window,
};

const Target = store_mod.Target;
const Asking = palette.Asking;
const MenuTarget = struct { host: store_mod.HostHandle, session: ?api.SessionId = null, window: ?api.WindowId = null, block: ?api.BlockId = null, row: ?rows.Key = null };
/// Move into Current Tab under way: each of the row's blocks, in layer
/// order, goes beside the one moved before it once rex answers that move,
/// the first beside the shown tab's focused block; a failed move stops it.
const Into = struct { host: store_mod.HostHandle, owner: store_mod.Owner, session: api.SessionId, window: api.WindowId, anchor: api.BlockId, next: usize = 0, moved_at: ?u64 = null };
/// Move Pane to New Tab under way. rex has no call that puts a block in a
/// new window, so a placeholder shell opens the tab, the pane moves beside
/// it, and the placeholder closes, as Rex.app does.
const Away = struct {
    host: store_mod.HostHandle,
    owner: store_mod.Owner,
    session: api.SessionId,
    block: api.BlockId,
    /// The tab the pane leaves, owed a balance.
    from: api.WindowId,
    /// The new tab and its placeholder, once the first call is answered.
    window: ?api.WindowId = null,
    placeholder: ?api.BlockId = null,
    picked: bool,
    then: ?Move = null,
};
const Move = struct { block: api.BlockId, to: rows.Tab, beside: api.BlockId };
/// Go to Directory under way: the pane that lists the folders, the folder
/// shown with its home and its folders (a listing's arena), and the owner of
/// the listing asked for. A listing's answer shows the palette again.
const Folder = struct {
    host: store_mod.HostHandle,
    session: api.SessionId,
    block: api.BlockId,
    owner: ?store_mod.Owner = null,
    arena: std.heap.ArenaAllocator,
    listing: insert_path.Listing = .{},
    folders: []const insert_path.Row = &.{},
    theirs: bool,
};
/// An act that opens or closes panes in up to two tabs, until rex answers
/// it: its revision owes the tabs a balance (Autobalance).
const Owing = struct { session: api.SessionId, windows: [2]?api.WindowId };
const Preview = struct {
    session: api.SessionId,
    window: api.WindowId,
    opener: api.BlockId,
    step: Step = .listing,

    const Step = union(enum) { listing, showing: api.BlockId, opening };
};
/// What the window waits on rex for, by the owner its replies come to
/// (store.open): what each needs once rex answers, or which of the window's
/// own records holds it. A wait ends by closing its owner (unwait).
const Wait = union(enum) {
    reload,
    /// The focused block's take; a later take replaces it.
    take,
    dropped: struct { block: api.BlockId, session: api.SessionId, window: ?api.WindowId },
    action: ActionCall,
    follow,
    into,
    /// `away`'s new tab, then its move.
    away,
    transfer: struct { move: Move, session: api.SessionId, window: api.WindowId },
    join: struct { move: Move, from: api.WindowId },
    owing: Owing,
    resized: layout.Ask,
    sized: api.BlockId,
    /// download_begin, for the download holding the owner.
    download,
    upload,
    clip_read,
    insert_path,
    /// `folder`'s listing.
    directory,
    preview: Preview,
    /// Focus Follows Mouse's focus_block for this block; a later one replaces it.
    hover: api.BlockId,
    lift: api.BlockId,
    closing: Closing,
    restart: api.BlockId,
};
/// What a close acts on, fixed when it asks: a rebuild or a re-sort doesn't
/// move it. `show` is the pane the question's line names.
const Closing = struct { host: store_mod.HostHandle, session: api.SessionId, subject: close.Subject, window: ?api.WindowId = null, block: ?api.BlockId = null, show: ?api.BlockId = null };
const Upload = struct { to: Target, serial: u64, owner: store_mod.Owner, job: UploadJob, shown: upload.Progress = .{} };
const Ended = union(enum) { landed, cancelled, host_gone, failed: desk_toasts.Toast };
const Carded = struct { at: popover.Anchor, card: card_mod.Card };
const card_gap = 6;
const UploadJob = union(enum) {
    asking: []upload.File,
    placing: struct { first: []u8, count: usize },
    sending: *upload.Batch,

    fn first(self: UploadJob) []const u8 {
        return switch (self) {
            .asking => |files| files[0].name,
            .placing => |items| items.first,
            .sending => |batch| batch.files[0].name,
        };
    }

    fn count(self: UploadJob) usize {
        return switch (self) {
            .asking => |files| files.len,
            .placing => |items| items.count,
            .sending => |batch| batch.files.len,
        };
    }

    fn deinit(self: UploadJob, a: std.mem.Allocator) void {
        switch (self) {
            .asking => |files| upload.freeFiles(a, files),
            .placing => |items| a.free(items.first),
            .sending => |batch| batch.destroy(),
        }
    }
};
/// A host file on its way: download_begin's answer, then its stream into
/// the file at path.
const Download = struct {
    serial: u64,
    to: Target,
    /// Until download_begin's answer.
    owner: ?store_mod.Owner,
    path: ?[:0]u8 = null,
    job: ?*download.Download = null,
    asked: ?[]u8 = null,

    fn deinit(self: *Download, a: std.mem.Allocator) void {
        if (self.asked) |p| a.free(p);
        if (self.job) |job| job.destroy();
        if (self.path) |p| a.free(p);
    }
};
/// A download's file, made on GLib's worker under the first name nothing
/// has; its answer always comes, holding the application until then.
const Making = struct {
    alloc: std.mem.Allocator,
    app: *c.GApplication,
    serial: u64,
    ticket: [16]u8,
    /// rex's name for the file.
    name: []u8,
    /// The tests' directory, else the one the worker finds.
    dir: ?[]const u8,
    dir_buf: [std.fs.max_path_bytes]u8 = undefined,
    fd: ?c_int = null,
    path: ?[:0]u8 = null,

    fn make(m: *Making) *Making {
        const dir = m.dir orelse downloadsDir(&m.dir_buf);
        m.dir = dir;
        var n: usize = 0;
        while (n <= transfers.max_unique) : (n += 1) {
            var nb: [512]u8 = undefined;
            const try_name = transfers.unique(&nb, m.name, n) orelse break;
            const path = std.fmt.allocPrintSentinel(m.alloc, "{s}/{s}", .{ dir, try_name }, 0) catch break;
            if (os.open(path, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, 0o644)) |fd| {
                m.fd = fd;
                m.path = path;
                break;
            } else |err| {
                m.alloc.free(path);
                if (err != error.PathAlreadyExists) break;
            }
        }
        return m;
    }

    /// Frees it, closing a descriptor no download took: all GLib may run
    /// on its worker, were the task unanswered.
    fn free(m: *Making) void {
        if (m.fd) |fd| os.close(fd);
        if (m.path) |path| m.alloc.free(path);
        m.alloc.free(m.name);
        g.unref(m.app);
        m.alloc.destroy(m);
    }
};

fn downloadsDir(buf: []u8) []const u8 {
    if (c.g_get_user_special_dir(c.G_USER_DIRECTORY_DOWNLOAD)) |found| if (c.g_file_test(found, c.G_FILE_TEST_IS_DIR) != 0) return std.mem.span(found);
    const home = std.mem.span(c.g_get_home_dir());
    const z = std.fmt.bufPrintSentinel(buf, "{s}/Downloads", .{home}, 0) catch return home;
    return if (c.g_file_test(z.ptr, c.G_FILE_TEST_IS_DIR) != 0) z else home;
}

/// Unlinks a partial file on GLib's worker, holding the application, and a
/// reference to it, until it has gone; nothing answers.
fn deleteFile(app: *c.GApplication, path: [:0]const u8) void {
    const file = c.g_file_new_for_path(path.ptr).?;
    defer g.unref(file);
    c.g_application_hold(app);
    c.g_file_delete_async(file, c.G_PRIORITY_DEFAULT, null, &deleted, g.ref(app));
}

fn deleted(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
    _ = c.g_file_delete_finish(@ptrCast(source), res, null);
    const app: *c.GApplication = @ptrCast(@alignCast(data));
    c.g_application_release(app);
    g.unref(app);
}

/// A finished download, for its toast's Show in Folder.
const Downloaded = struct { serial: u64, path: [:0]u8 };
/// The most finished downloads held: an older one's Show in Folder goes.
const max_downloaded = 8;
const ClipRead = struct { to: Target, id: u64, owner: store_mod.Owner, text: std.ArrayList(u8) = .empty };
const ClipAnswer = struct { window: *Window, alloc: std.mem.Allocator, block: api.BlockId };
const Asks = clipboard_query.Asks(store_mod.HostHandle);
/// What the pane pill shows, so a change redraws it once: the pane it is
/// on, the sequence's lead and depth with the panel open or not, and the
/// newest mode.
const PillShown = struct {
    block: ?api.BlockId = null,
    frame: ?*@import("tab_area.zig").Frame = null,
    lead: ?*const keymap.Binding = null,
    depth: u8 = 0,
    open: bool = false,
    mode: ?[*]const u8 = null,
    modes: u8 = 0,
};
const max_copy_bytes = 1 << 20;
const page_bytes = 983040;

/// The app that opens a scheme's links, valid during its answer only.
pub const LinkApp = struct { name: []const u8, id: []const u8 };

/// How a link reaches the system: GTK's launcher and GIO's default apps,
/// which the window tests replace so no test opens a browser.
pub const Opener = struct {
    ctx: ?*anyopaque = null,
    open: *const fn (?*anyopaque, *Window, [:0]const u8) void = Window.launchUri,
    file: *const fn (?*anyopaque, *Window, [:0]const u8) void = Window.launchFile,
    /// A scheme's default app, looked up for the held ask `serial`, which
    /// `Window.linkApp` answers.
    app: *const fn (?*anyopaque, *Window, [:0]const u8, u64) void = Window.defaultApp,
};

const LinkAsk = struct {
    serial: u64,
    url: []u8,
    scheme: [:0]u8,
    /// The scheme's app, "" until it is found.
    app: []const u8 = "",

    fn deinit(self: LinkAsk, a: std.mem.Allocator) void {
        a.free(self.url);
        a.free(self.scheme);
        a.free(self.app);
    }
};

/// The most link asks held: an older one's toast goes.
const max_link_asks = 8;

const Start = struct {
    state: hosts.Start = .given,
    err_fd: c_int = -1,
    watch: c.guint = 0,
    said: [max]u8 = undefined,
    said_len: usize = 0,
    /// The -S the start gives rex.
    socket: [256]u8 = undefined,

    const max = 240;

    fn say(self: *Start, text: []const u8) void {
        const n = @min(text.len, max);
        @memcpy(self.said[0..n], text[0..n]);
        self.said_len = n;
    }

    pub fn saidText(self: *const Start) []const u8 {
        return self.said[0..self.said_len];
    }
};

/// What the Server page runs to learn the rex a restart would start.
const version_rex = [_]?[*:0]const u8{ "rex", "--autostart=false", "version", null };

fn addressOf(h: *const store_mod.Host) []const u8 {
    return switch (h.troubleTry()) {
        .tcp => |t| t.host,
        .unix => "",
        .ssh => |address| endpoint.sshLogin(address),
    };
}

fn sinceLine(a: std.mem.Allocator, wall_ms: i64) []const u8 {
    const since = c.g_date_time_new_from_unix_local(@divTrunc(wall_ms, 1000)) orelse return "";
    defer c.g_date_time_unref(since);
    const hm = c.g_date_time_format(since, "%H:%M") orelse return "";
    defer c.g_free(hm);
    return std.fmt.allocPrint(a, "Since {s}", .{std.mem.span(hm)}) catch "";
}

pub const Window = struct {
    alloc: std.mem.Allocator,
    store: *store_mod.Store,
    place: place_mod.Place,
    collapsed: rows.Collapsed = .{},
    arena: std.heap.ArenaAllocator,
    window: *c.GtkWidget,
    style: Style,
    theme: theme.Theme = .{},
    sidebar: sidebar_mod.Sidebar,
    revealer: *c.GtkWidget,
    bar: tab_bar.TabBar,
    corner: pane_header.DottedButton,
    stack: *c.GtkWidget,
    status: *c.GtkWidget,
    empty: *c.GtkWidget,
    tabs: TabArea,
    /// The font sets the panes draw with, one per configuration.
    font_sets: font.Cache,
    status_retry: *c.GtkWidget,
    status_details: *c.GtkWidget,
    status_start: *c.GtkWidget,
    /// What Start Rex Server runs when a test gives it; else
    /// hosts.startArgv on the own host's socket.
    start_argv: ?[]const ?[*:0]const u8 = null,
    start: Start = .{},
    /// What the Server page runs for the installed rex's version, once; the
    /// version it printed, and the running child while it waits.
    version_argv: []const ?[*:0]const u8 = &version_rex,
    installed: ?[]u8 = null,
    installed_cancel: ?*c.GCancellable = null,
    /// A restart waits for the stopped server to go down before it starts one.
    restarting: bool = false,
    asking_server: enum { stop, restart } = .stop,
    /// The host whose trouble the open popover shows, when it offers Retry:
    /// Retry dials it, and its up or its going ends the popover.
    trouble_host: ?store_mod.HostHandle = null,
    cfg: config.Loaded,
    /// Where config.toml is read from, when HOME or XDG_CONFIG_HOME says.
    config_dir: ?[]u8 = null,
    /// The shortcuts recorded in the desk, held once: shortcuts.json's layer,
    /// which the store sends rex with every keymap request.
    shortcuts: shortcuts_mod.Shortcuts,
    /// Change Shortcut…'s rows, and the one being recorded, in this arena
    /// until the next list opens.
    shortcut_arena: std.heap.ArenaAllocator,
    /// The key the recorder took: its repeats go nowhere once it closes.
    swallowed: ?c.guint = null,
    /// The watches on config.toml, the themes directory and the theme files
    /// the load read.
    monitors: std.ArrayList(*c.GFileMonitor) = .empty,
    /// The reload waiting for a quiet 100 ms after the last change.
    reload_source: c.guint = 0,
    /// When config.toml is read again, around nom's own writes.
    reload: kept_mod.Reload = .{},
    /// Loads read, and loads applied: a load equal to the one held is read
    /// and dropped.
    config_reads: u32 = 0,
    config_applies: u32 = 0,
    /// The last load's problems, as notice.linesHash reads them.
    problems_hash: u64 = 0,
    /// init.lua's problems as last shown, as notice.linesHash reads them.
    init_hash: u64 = 0,
    /// Reload Config's answer, until the own host's keymap of that load is
    /// held: the toast counts the problems of both.
    reload_answer: ?[]u8 = null,
    settings: ?*settings_gui.Settings = null,
    /// Change Theme…'s rows by name, as the palette lists them.
    theme_names: std.ArrayList([]u8) = .empty,
    palette: palette.Palette,
    keymap: keymap.Keymap,
    queueing: bool = false,
    scripts: std.ArrayList(Script) = .empty,
    scripts_arena: std.heap.ArenaAllocator,
    script_sent: struct { from_ns: u64 = 0, to_ns: u64 = 0, named: bool = false } = .{},
    follow: ?Follow = null,
    ahead: typeahead.Typeahead,
    closed_on: std.ArrayList(close.Closed) = .empty,
    undo: struct { pressed_ns: u64 = 0, picked: bool = false } = .{},
    minimized: std.ArrayList(api.LayerId) = .empty,
    claim: claim_mod.Claim = .{},
    dropped: ?claim_mod.Dropped = null,
    waits: std.AutoArrayHashMapUnmanaged(store_mod.Owner, Wait) = .empty,
    /// Focus Follows Mouse's last focus_block, until rex's view has its answer.
    asked: ?pointer.Asked = null,
    history: history.History = .{},
    history_on: ?store_mod.HostHandle = null,
    asks: Asks = .{},
    clip_read: ?ClipRead = null,
    /// Insert Path's popover, until the next one opens, and the paths it
    /// typed on each host.
    insert_path: ?*InsertPathView = null,
    recents: insert_path.Recents = .{},
    uploads: std.ArrayList(Upload) = .empty,
    uploaded: desk_uploads.List = .{},
    uploads_popover: ?UploadsPopover = null,
    audio: audio_mod.Audio = undefined,
    downloads: std.ArrayList(Download) = .empty,
    downloaded: std.ArrayList(Downloaded) = .empty,
    download_serial: u64 = 0,
    upload_serial: u64 = 0,
    /// Where downloads go; null is the desktop's Downloads directory. The
    /// window tests set it.
    downloads_dir: ?[]const u8 = null,
    app: *c.AdwApplication,
    attention: status.Attention = .{},
    posted: std.AutoHashMapUnmanaged(status.Key, void) = .empty,
    throttle: notify.Throttle = .{},
    /// Rebuilds the list every 30 s while Activity shows, for its ages.
    ages_source: c.guint = 0,
    badge: usize = 0,
    prompt: ?OpenPrompt = null,
    /// The one timeout that asks again whether the prompt's time is up.
    prompt_timer: c.guint = 0,
    ask_timer: c.guint = 0,
    keymap_from: ?store_mod.HostHandle = null,
    keymap_gen: u32 = 0,
    /// The keys whose press ran a binding, until their release: a press of
    /// one held is a repeat.
    consumed: std.StaticBitSet(256) = .empty,
    /// The keys whose press went on to the terminal, until their release:
    /// a held one's repeats go there too, never decided again.
    passed: std.StaticBitSet(256) = .empty,
    passed_to: ?api.BlockId = null,
    presses: press.State = .{},
    forwarded: ?press.Forward = null,
    lua_key: ?c.guint = null,
    /// Show Keys was clicked: the hint pill is a panel of the next keys,
    /// until the sequence ends.
    hints_open: bool = false,
    pill_shown: PillShown = .{},
    fwd: forward.Forwards,
    forward_failures: i32 = 0,
    /// This computer's hostname, read once at start: the label rex's CLI,
    /// and so each forward's child, gives its client.
    machine_buf: [std.posix.HOST_NAME_MAX]u8 = undefined,
    machine: []const u8 = "",
    /// Fires when the next starting forward runs out of time.
    forward_timer: c.guint = 0,
    login_timer: c.guint = 0,
    awaited: ?store_mod.HostHandle = null,
    audio_timer: c.guint = 0,
    /// The person's choices prefs.json keeps, which gui draws.
    choices: kept_mod.Choices,
    /// prefs.json's saver, the application's.
    prefs_save: *save_mod.Save,
    /// The sidebar's list as last built, in the arena: a row's click or menu
    /// resolves its key here.
    listed: rows.List = .{},
    popovers: popover.Popovers = undefined,
    menu_target: ?MenuTarget = null,
    /// The Disconnected Hosts group is open; not saved.
    paused_open: bool = false,
    added: store_mod.IdSet = .{},
    wakes: wakes_mod.Wakes = undefined,
    /// The own server's hosts.list answer whose diagnostics were last shown.
    hosts_seen: u32 = 0,
    /// The open Edit Host sheet, and the host it edits; the host Remove asks
    /// about.
    edit: ?*edit_host.Dialog = null,
    editing: ?store_mod.HostHandle = null,
    removing: ?store_mod.HostHandle = null,
    /// The open menu's items, and its submenu's choices' session ids in
    /// the order they opened: a refresh doesn't change what an index picks.
    /// Their words are the store's, read as the menu is built.
    menu_items: [actions.max_menu]actions.MenuItem = undefined,
    menu_len: usize = 0,
    menu_choices: std.ArrayList(actions.Choice) = .empty,
    menu_text: [4096]u8 = undefined,
    into: ?Into = null,
    into_blocks: std.ArrayList(api.BlockId) = .empty,
    away: ?Away = null,
    /// Go to Directory's folder: listed by the pane's program, one list at a time.
    folder: ?Folder = null,
    asked_close: ?Closing = null,
    rated: ?*c.GdkMonitor = null,
    /// When the hover card shows, on `clock`; the one timeout that asks it again.
    hover: hover_mod.Hover = .{},
    hover_source: c.guint = 0,
    card_print: u64 = 0,
    /// Toolbar Behavior: when the sidebar's title row shows, on the same clock.
    title_row: hover_mod.TitleRow = .{},
    title_source: c.guint = 0,
    close_source: c.guint = 0,
    /// The monotonic clock in ms the hover card's timing reads; tests pass their own.
    clock: *const fn () u64 = os.monotonicMs,
    wall: *const fn () i64 = os.realNow,
    frames: stats_overlay.Frames = .{},
    stats: stats_overlay.Overlay = .{},
    toasts: toasts.Toasts = undefined,
    opener: Opener = .{},
    link_asks: std.ArrayList(LinkAsk) = .empty,
    link_serial: u64 = 0,
    /// Cancels the launches in flight when the window goes.
    launches: *c.GCancellable = undefined,
    skill_call: ?integrations.Call = null,
    update: update_mod.Check,
    update_fetch: *const fn ([]const u8) update_mod.Answer = fetchLatest,
    update_timer: c.guint = 0,
    update_from: install.From = .{},
    update_job: ?*install.Install = null,
    relaunching: ?[:0]const u8 = null,

    pub fn create(alloc: std.mem.Allocator, app: *c.AdwApplication, store: *store_mod.Store, prefs_save: *save_mod.Save, listen: *const fn (*wakes_mod.Wakes) void, devices: audio_mod.Devices) !*Window {
        const self = try alloc.create(Window);
        const config_dir = config.configDir(alloc) catch null;
        const cfg = try if (config_dir) |dir| config.startup(alloc, dir) else config.parse(alloc, "");
        const window = c.adw_application_window_new(@ptrCast(app)).?;
        c.gtk_window_set_title(@ptrCast(window), "nom");
        c.gtk_window_set_default_size(@ptrCast(window), 900, 600);
        self.* = .{
            .alloc = alloc,
            .store = store,
            .place = .{ .alloc = alloc },
            .arena = .init(alloc),
            .window = window,
            .style = Style.init(window),
            .sidebar = undefined,
            .revealer = c.gtk_revealer_new().?,
            .bar = undefined,
            .corner = undefined,
            .stack = c.gtk_stack_new().?,
            .status = c.adw_status_page_new().?,
            .empty = c.adw_status_page_new().?,
            .tabs = undefined,
            .font_sets = .{ .alloc = alloc },
            .status_retry = c.gtk_button_new_with_label("Retry").?,
            .status_details = c.gtk_button_new_with_label(hosts.login_details).?,
            .status_start = c.gtk_button_new_with_label(hosts.start_label).?,
            .cfg = cfg,
            .config_dir = config_dir,
            .shortcuts = if (config_dir) |dir| shortcuts_mod.Shortcuts.load(alloc, dir) else .{ .arena = .init(alloc) },
            .shortcut_arena = .init(alloc),
            .palette = undefined,
            .keymap = try keymap.Keymap.defaults(alloc),
            .app = app,
            .fwd = .{ .alloc = alloc },
            .ahead = .init(alloc),
            .scripts_arena = .init(alloc),
            .choices = .{ .alloc = alloc },
            .prefs_save = prefs_save,
            .update = .{ .alloc = alloc, .version = build_options.version, .feed = update_mod.release_page },
        };
        self.launches = c.g_cancellable_new().?;
        self.wakes = .{ .woke = .{ .ctx = self, .func = woke, .sleeping = sleeping } };
        listen(&self.wakes);
        self.audio.init(alloc, store, devices);
        self.audio.lines.say = .{ .ctx = self, .func = audioSaid };
        desktop_notification.install(app, notificationClicked, self);
        self.palette.init(alloc, &self.cfg.config, &self.style, .{ .ctx = self, .closed = paletteClosed });
        self.toasts.init(alloc, cfg.config.notifications.position, .{ .ctx = self, .button = toastButton, .keyboard_back = popoverClosed, .now_ms = nowMs, .chord = dismissChord });
        const keyc = c.gtk_event_controller_key_new().?;
        c.gtk_event_controller_set_propagation_phase(keyc, c.GTK_PHASE_CAPTURE);
        g.connect(keyc, "key-pressed", &windowKey, self);
        g.connect(keyc, "key-released", &windowKeyUp, self);
        c.gtk_widget_add_controller(window, keyc);
        const clicks = c.gtk_gesture_click_new().?;
        c.gtk_gesture_single_set_button(@ptrCast(clicks), 0);
        c.gtk_event_controller_set_propagation_phase(@ptrCast(clicks), c.GTK_PHASE_CAPTURE);
        g.connect(clicks, "pressed", &windowPressed, self);
        c.gtk_widget_add_controller(window, @ptrCast(clicks));
        const styles = c.adw_style_manager_get_default();
        c.adw_style_manager_set_color_scheme(styles, colorScheme(cfg.config.appearance.scheme));
        self.machine = os.hostname(&self.machine_buf);
        self.theme = self.cfg.theme(c.adw_style_manager_get_dark(styles) != 0);
        self.sidebar.init(alloc, .{ .ctx = self, .event = sidebarSignal, .chord = paneChord });
        self.bar.init(alloc, .{ .ctx = self, .event = sidebarSignal, .chord = paneChord });
        self.tabs.init(alloc, &self.cfg.config, .{ .ctx = self, .focus = focusBlock, .resize = resizePane, .letGo = dividerLetGo, .terminal = makeTerminal, .clip = clipAnswered, .move = moveLayer, .hover = hoverBlock, .corner = cornerChosen, .drop = dropPane, .keyboardHeld = keyboardHeld, .header = .{ .ctx = self, .event = paneEvent, .chord = paneChord } });
        self.build();
        self.settleLook();
        self.loadPrefs();
        prefs_save.attach(self.keeps(), .{ .ctx = self, .func = written });
        store.setLabel(cfg.config.label);
        ssh_tunnel.useAgent(cfg.config.ssh.agent_socket);
        store.recorded = self.shortcuts.entries;
        store.want_for = .{ .ctx = self, .func = wantFor };
        self.showProblems();
        self.showShortcutsProblem();
        self.watchConfig();
        // The person's whole themes list, off the main thread.
        self.reloadNow();
        g.connect(styles, "notify::dark", g.bind3(Window, Window.themeChanged), self);
        g.connect(c.gtk_settings_get_default(), "notify::gtk-enable-animations", g.bind3(Window, Window.settleLook), self);
        g.connect(c.gtk_settings_get_default(), "notify::gtk-interface-reduced-motion", g.bind3(Window, Window.settleLook), self);
        g.connect(window, "notify::is-active", g.bind3(Window, Window.activeChanged), self);
        g.connect(window, "notify::visible-dialog", g.bind3(Window, Window.dialogChanged), self);
        g.connect(self.popovers.menu, "notify::visible", g.bind3(Window, Window.popoverChanged), self);
        g.connect(self.popovers.ask, "notify::visible", g.bind3(Window, Window.popoverChanged), self);
        g.connect(self.palette.root, "notify::visible", g.bind3(Window, Window.showNumbers), self);
        g.connect(self.palette.root, "notify::visible", g.bind3(Window, Window.paletteShown), self);
        for ([_]*c.GtkWidget{ self.sidebar.list, self.bar.root, self.tabs.overlay }) |watched| {
            const events = c.gtk_event_controller_legacy_new().?;
            c.gtk_event_controller_set_propagation_phase(events, c.GTK_PHASE_CAPTURE);
            g.connect(events, "event", &pressOrScrollDismissesCard, self);
            c.gtk_widget_add_controller(watched, events);
        }
        // The pointer at the window's top shows the title row, under Toolbar
        // Behavior; in the capture phase, so the row under it hears nothing less.
        const top = c.gtk_event_controller_motion_new().?;
        c.gtk_event_controller_set_propagation_phase(top, c.GTK_PHASE_CAPTURE);
        g.connect(top, "motion", &windowMotion, self);
        g.connect(top, "leave", g.bind(Window, Window.windowLeft), self);
        c.gtk_widget_add_controller(window, top);
        modifiers.watch(self.display(), g.bind3(Window, Window.showNumbers), self);
        g.connect(window, "destroy", g.bind(Window, Window.destroyed), self);
        self.frames.follow(window);
        c.gtk_window_present(@ptrCast(window));
        const surface = c.gtk_native_get_surface(@ptrCast(window)).?;
        g.connect(surface, "enter-monitor", g.bind3(Window, Window.followRate), self);
        g.connect(surface, "leave-monitor", g.bind3(Window, Window.followRate), self);
        g.connect(surface, "notify::state", g.bind3(Window, Window.observeStatus), self);
        return self;
    }

    fn build(self: *Window) void {
        const row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        // A fade, not a slide: the revealer holds the sidebar's width until
        // the fade ends, so the panes resize once a toggle, not on every
        // frame. The fade's end is heard from here, before
        // loadPrefs, so a sidebar restored hidden takes no width either.
        c.gtk_revealer_set_transition_type(@ptrCast(self.revealer), c.GTK_REVEALER_TRANSITION_TYPE_CROSSFADE);
        c.gtk_revealer_set_child(@ptrCast(self.revealer), self.sidebar.root);
        c.gtk_revealer_set_reveal_child(@ptrCast(self.revealer), 1);
        c.gtk_box_append(@ptrCast(row), self.revealer);
        g.connect(self.revealer, "notify::child-revealed", g.bind3(Window, Window.faded), self);

        c.gtk_box_append(@ptrCast(self.sidebar.header), self.toggleButton().button);
        self.sidebar.finishHeader();

        c.gtk_widget_add_css_class(self.status, "nom-host-page");
        c.adw_status_page_set_title(@ptrCast(self.status), "nom");
        c.adw_status_page_set_description(@ptrCast(self.status), "Connecting");
        const status_buttons = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_set_halign(status_buttons, c.GTK_ALIGN_CENTER);
        for ([_]*c.GtkWidget{ self.status_retry, self.status_details, self.status_start }) |b| {
            c.gtk_widget_add_css_class(b, "pill");
            c.gtk_widget_set_visible(b, 0);
            c.gtk_box_append(@ptrCast(status_buttons), b);
        }
        c.gtk_widget_add_css_class(self.status_start, "suggested-action");
        g.connect(self.status_retry, "clicked", g.bind(Window, Window.statusRetry), self);
        g.connect(self.status_details, "clicked", g.bind(Window, Window.statusDetails), self);
        g.connect(self.status_start, "clicked", g.bind(Window, Window.startServer), self);
        c.adw_status_page_set_child(@ptrCast(self.status), status_buttons);
        _ = c.gtk_stack_add_named(@ptrCast(self.stack), self.status, "status");
        const column = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_set_hexpand(self.tabs.overlay, 1);
        c.gtk_widget_set_vexpand(self.tabs.overlay, 1);
        c.gtk_box_append(@ptrCast(column), self.tabs.overlay);
        c.adw_status_page_set_icon_name(@ptrCast(self.empty), "tab-new-symbolic");
        c.adw_status_page_set_title(@ptrCast(self.empty), "No tabs");
        const open = c.gtk_button_new_with_label("New Tab").?;
        c.gtk_widget_set_halign(open, c.GTK_ALIGN_CENTER);
        c.gtk_widget_add_css_class(open, "pill");
        c.gtk_widget_add_css_class(open, "suggested-action");
        g.connect(open, "clicked", g.bind(Window, Window.newTabClicked), self);
        c.adw_status_page_set_child(@ptrCast(self.empty), open);
        c.gtk_widget_set_vexpand(self.empty, 1);
        c.gtk_widget_set_visible(self.empty, 0);
        c.gtk_box_append(@ptrCast(column), self.empty);
        _ = c.gtk_stack_add_named(@ptrCast(self.stack), column, "tabs");
        c.gtk_stack_set_transition_type(@ptrCast(self.stack), c.GTK_STACK_TRANSITION_TYPE_CROSSFADE);

        c.gtk_widget_set_hexpand(self.stack, 1);
        c.gtk_box_append(@ptrCast(row), self.stack);

        const outer = c.gtk_overlay_new().?;
        self.popovers.init(outer, .{ .ctx = self, .func = popoverClosed });
        for ([_]*c.GtkWidget{ self.popovers.menu, self.popovers.ask }) |box| {
            const heard = c.gtk_event_controller_key_new().?;
            c.gtk_event_controller_set_propagation_phase(heard, c.GTK_PHASE_CAPTURE);
            g.connect(heard, "key-pressed", &popoverKey, self);
            g.connect(heard, "key-released", &windowKeyUp, self);
            c.gtk_widget_add_controller(box, heard);
        }
        c.gtk_overlay_set_child(@ptrCast(outer), row);
        self.corner = self.toggleButton();
        c.gtk_widget_set_halign(self.corner.button, c.GTK_ALIGN_START);
        c.gtk_widget_set_valign(self.corner.button, c.GTK_ALIGN_START);
        c.gtk_widget_set_margin_top(self.corner.button, 6);
        c.gtk_widget_set_margin_start(self.corner.button, 6);
        c.gtk_overlay_add_overlay(@ptrCast(outer), self.corner.button);
        self.sidebar.placeEdge(outer);
        g.connect(outer, "get-child-position", &edgeAt, self);
        c.gtk_overlay_add_overlay(@ptrCast(outer), self.bar.root);
        c.gtk_overlay_add_overlay(@ptrCast(outer), self.toasts.box);
        c.gtk_overlay_add_overlay(@ptrCast(outer), self.palette.root);
        self.tabs.placeLabel(outer);
        c.adw_application_window_set_content(@ptrCast(self.window), outer);
    }

    fn toggleButton(self: *Window) pane_header.DottedButton {
        const t = pane_header.DottedButton.init("sidebar-show-symbolic", "Toggle Sidebar");
        g.connect(t.button, "clicked", g.bind(Window, Window.toggleSidebar), self);
        return t;
    }

    fn edgeAt(_: *c.GtkOverlay, widget: *c.GtkWidget, out: *c.GdkRectangle, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        var at: c.graphene_rect_t = undefined;
        if (widget != self.sidebar.edge or c.gtk_widget_compute_bounds(self.sidebar.root, c.gtk_widget_get_parent(widget), &at) == 0) return 0;
        const r = layout.boundary(at.origin.x + at.size.width, self.tabs.gap(), self.tabs.gripWidth(), @floatFromInt(c.gtk_widget_get_height(self.window)));
        out.* = .{ .x = r[0], .y = r[1], .width = r[2], .height = r[3] };
        return 1;
    }

    fn settleToggle(self: *Window) void {
        const page = c.gtk_stack_get_visible_child_name(@ptrCast(self.stack));
        const carried = page != null and std.mem.eql(u8, std.mem.span(page), "tabs") and c.gtk_widget_get_visible(self.tabs.overlay) != 0 and self.tabs.carrier() != null;
        const seat = hover_mod.toggleSeat(self.cfg.config.sidebar.layout, self.choices.sidebar, self.title_row.shown(self.clock()), carried);
        g.setVisible(self.corner.button, seat == .corner);
        g.setVisible(self.corner.dot, self.badge > 0);
        self.tabs.showToggle(seat == .pane, self.badge > 0);
    }

    pub fn toggleSidebar(self: *Window) void {
        const shown = !self.choices.sidebar;
        self.choices.set(.sidebar, shown);
        // The window takes the width as the revealer appears: a show that
        // reverses a hide still fading finds it there already.
        const appears = shown and c.gtk_widget_get_visible(self.revealer) == 0;
        self.setSidebar();
        if (appears) self.stretchFor(true);
    }

    fn above(self: *const Window) bool {
        return self.cfg.config.sidebar.layout == .above;
    }

    /// The end of a fade. A hidden sidebar takes no width: a revealer only
    /// hides its child and keeps its width, so the revealer itself goes,
    /// and the window gives the width back then, as the panes would take it.
    fn faded(self: *Window) void {
        const r: *c.GtkRevealer = @ptrCast(self.revealer);
        if (c.gtk_revealer_get_reveal_child(r) != 0 or c.gtk_revealer_get_child_revealed(r) != 0) return;
        if (c.gtk_widget_get_visible(self.revealer) == 0) return;
        c.gtk_widget_set_visible(self.revealer, 0);
        self.stretchFor(false);
    }

    /// Without Preserve Width, showing the sidebar widens the window by its
    /// width as the revealer appears and hiding it narrows the window again
    /// as the revealer goes at the end of the fade, unless the window is
    /// maximized, fullscreen or tiled, where it has no say in its size.
    fn stretchFor(self: *Window, shown: bool) void {
        if (self.cfg.config.sidebar.preserve_width or self.above()) return;
        const win: *c.GtkWindow = @ptrCast(self.window);
        if (c.gtk_window_is_maximized(win) != 0 or c.gtk_window_is_fullscreen(win) != 0) return;
        const surface = c.gtk_native_get_surface(@ptrCast(self.window)) orelse return;
        const tiled = c.GDK_TOPLEVEL_STATE_TILED | c.GDK_TOPLEVEL_STATE_TOP_TILED | c.GDK_TOPLEVEL_STATE_RIGHT_TILED | c.GDK_TOPLEVEL_STATE_BOTTOM_TILED | c.GDK_TOPLEVEL_STATE_LEFT_TILED;
        if (c.gdk_toplevel_get_state(@ptrCast(surface)) & tiled != 0) return;
        const by: c_int = self.sidebar.width();
        const width = c.gtk_widget_get_width(self.window);
        c.gtk_window_set_default_size(win, if (shown) width + by else @max(width - by, 1), c.gtk_widget_get_height(self.window));
    }

    fn setSidebar(self: *Window) void {
        const shown = self.choices.sidebar and !self.above();
        if (shown) c.gtk_widget_set_visible(self.revealer, 1);
        c.gtk_revealer_set_reveal_child(@ptrCast(self.revealer), @intFromBool(shown));
        g.setVisible(self.sidebar.edge, shown);
        if (!shown and self.keyboardIn(self.sidebar.root)) self.tabs.grab();
        self.settleToggle();
    }

    /// prefs.json, read before the window is presented: its place goes in
    /// the own host's first hello. The window then draws the choices.
    fn loadPrefs(self: *Window) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        if (self.prefs_save.path) |path| {
            const saved = prefs.load(arena.allocator(), path);
            self.prefs_save.saver.unreadable = saved.unreadable;
            self.keeps().apply(self.alloc, saved.prefs);
        }
        self.setSidebar();
        if (self.choices.mode == .activity) c.gtk_toggle_button_set_active(@ptrCast(self.sidebar.activity), 1);
        self.sidebar.setWidth(self.choices.width);
    }

    pub fn keeps(self: *Window) kept_mod.Kept {
        return .{ .store = self.store, .place = &self.place, .attention = &self.attention, .collapsed = &self.collapsed, .recents = &self.recents, .choices = &self.choices, .update = &self.update };
    }

    pub fn untrust(self: *Window, scheme: []const u8) void {
        self.choices.untrust(scheme);
        self.refresh();
    }

    fn forgetHost(self: *Window, h: *store_mod.Host) void {
        self.audio.lines.forget(h);
        // Its outcomes end their waits first, a removed host's lost replies
        // among them.
        _ = self.readOutcomesOf(h);
        // What is kept by the host's key stays while another host has it,
        // as one listed again with new endpoints does.
        if (h.key) |k| if (!self.store.heldElsewhere(h)) {
            self.choices.dropChosen(k);
            self.place.forget(k);
        };
        if (self.tabs.host == h.handle) self.clearTab();
        if (self.prompt) |p| if (p.host == h.handle) self.dropPrompt();
        self.toasts.dismiss(.{ .host_unreachable = h.handle });
        if (self.showsWait(h)) self.palette.close();
        self.toasts.dismiss(.{ .host_waiting = h.handle });
        self.added.remove(self.alloc, h.listed_id);
        if (self.editing == h.handle) if (self.edit) |d| d.close();
        self.endTrouble(h);
        while (self.asks.of(h.handle)) |held_ask| self.tabs.askClipboard(held_ask.block, false);
        if (self.follow) |f| if (f.host == h.handle) self.endFollow();
        if (h.key) |k| self.fwd.stopHost(self.store.keyText(k));
        self.dropAll(&self.downloads, h, endDownload, null);
        self.dropAll(&self.uploads, h, endUpload, .host_gone);
        self.attention.forget(h);
        for (h.views.keys()) |s| self.place.oweNone(s);
        self.throttle.forget(h.key orelse return);
    }

    /// The popover that says why `h` is down goes once it is up or gone.
    fn endTrouble(self: *Window, h: *store_mod.Host) void {
        if (self.trouble_host != h.handle) return;
        self.trouble_host = null;
        // Only a trouble's popover goes: the ask popover may hold a close question by now.
        if (self.popovers.asked()) |box| if (c.gtk_widget_has_css_class(box, "nom-trouble") != 0) self.popovers.close(.ask);
    }

    /// A listed id rex no longer names: what nom keeps by its key goes.
    fn dropKey(self: *Window, k: store_mod.HostKey) void {
        self.attention.drop(k);
        self.collapsed.drop(k);
        self.choices.dropChosen(k);
        self.place.drop(k);
        self.recents.drop(self.store.keyText(k)) catch {};
    }

    pub fn pump(self: *Window) void {
        const old = watch.main.mark.label(.pump, 0);
        defer watch.main.mark.back(old);
        self.store.pump();
        for (self.store.gone.items) |h| self.forgetHost(h);
        // A host up: the panes it shows whose stream isn't open dial at once,
        // since the link that failed was likely on their path too. Before refresh, as
        // those on screen now are the ones that lived through the down;
        // refresh may make new ones.
        for (self.store.ups.items) |h| {
            self.toasts.dismiss(.{ .host_unreachable = h.handle });
            self.endTrouble(h);
            if (self.tabs.host == h.handle) for (self.tabs.terms()) |f| if (f.term) |t| t.pane.send(.{ .retry = .link_up });
        }
        for (self.store.unlisted.items) |k| self.dropKey(k);
        self.settleWaits();
        for (self.store.hosts.items) |h| if (self.added.has(h.listed_id)) self.settleAdded(h);
        self.settleServer();
        if (self.store.ownHost()) |own| if (own.hosts_gen != self.hosts_seen) {
            self.hosts_seen = own.hosts_gen;
            self.showInitProblems(own);
        };
        self.settleDrops();
        self.audio.lines.serve();
        self.readOutcomes();
        self.settleAudio();
        self.showFailures();
        self.readRaised();
        self.runScripts();
        self.showChanges();
        self.servePanes();
        self.serveUploads();
        self.serveDownloads();
        self.serveUpdate();
        self.fwd.reap();
    }

    fn showChanges(self: *Window) void {
        if (!self.store.dirty) return;
        self.store.dirty = false;
        self.refresh();
    }

    pub fn refresh(self: *Window) void {
        const old = watch.main.mark.label(.refresh, 0);
        defer watch.main.mark.back(old);
        self.settleFollow();
        self.settleForward();
        self.settlePlace();
        self.observeStatus();
        _ = self.arena.reset(.retain_capacity);
        self.listed = (if (self.above()) rows.bar(self.arena.allocator(), self.rowsInput()) else rows.build(self.arena.allocator(), self.rowsInput())) catch .{};
        self.refreshContent();
        self.showTab();
        self.evenTabs();
        self.syncKeymap();
        self.settleReload();
        self.settlePrompt();
        self.settleBoxes();
        if (self.hover.on()) |key| if (key == .row and rows.find(self.listed, key.row) == null) self.dismissCard() else self.hoverTick();
        self.showNumbers();
        self.settleAsks();
        self.showPills();
        self.titleTick();
        self.syncHistory();
        if (self.settings) |open| open.follow();
        self.uploaded.prune(self.store);
        self.showUploads();
    }

    /// Back and Forward show under Show Back and Forward Buttons, lit while
    /// the shown host is up and history has a way to go (desk/history.zig).
    fn syncHistory(self: *Window) void {
        const up = if (self.shownHost()) |h| h.isUp() else false;
        for ([_]sidebar_mod.Navigation{ self.sidebar.navigation, self.bar.navigation }) |buttons| buttons.set(self.cfg.config.sidebar.back_forward_buttons, up and self.history.canBack(), up and self.history.canForward());
    }

    fn windowMotion(_: *c.GtkEventControllerMotion, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        self.tabs.notePointer(.{ x, y });
        self.title_row.pointer(y, self.titleHeight(), self.clock());
        self.titleTick();
    }

    fn windowLeft(self: *Window) void {
        self.title_row.pointer(null, self.titleHeight(), self.clock());
        self.titleTick();
    }

    fn titleHeight(self: *const Window) u32 {
        return if (self.above()) tab_bar.height else self.sidebar.titleRowHeight();
    }

    /// Shows the title row as desk/hover.zig says it shows now, and sets the
    /// one timeout for when to ask again; the timeout calls it, and so can a
    /// test that steps its own clock.
    pub fn titleTick(self: *Window) void {
        g.stopSource(&self.title_source);
        const now = self.clock();
        self.title_row.set(self.cfg.config.sidebar.title_row);
        self.title_row.hold(self.above() and (self.popovers.takesKeys() or self.bar.dragging), now);
        self.title_row.settle(now);
        self.sidebar.setTitleRow(self.title_row.shown(now));
        c.gtk_revealer_set_reveal_child(@ptrCast(self.bar.root), @intFromBool(self.above() and self.title_row.shown(now)));
        self.settleToggle();
        if (self.title_row.next()) |at| self.title_source = c.g_timeout_add(@intCast(@max(at -| now, 1)), &titleTimer, self);
    }

    fn titleTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.title_source = 0;
        self.titleTick();
        return 0;
    }

    fn rowsInput(self: *Window) rows.Input {
        return .{ .store = self.store, .place = &self.place, .collapsed = &self.collapsed, .attention = &self.attention, .cfg = &self.cfg.config, .mode = self.choices.mode, .by = self.choices.by, .now_ms = os.realNow(), .query = g.editableText(self.sidebar.filter), .own = self.ownForwards(), .machine = self.machine, .paused_open = self.paused_open, .hosts = self.choices.hosts, .motion = g.animationsOn() };
    }

    /// The forwards this run's children listen on, in the arena.
    pub fn ownForwards(self: *Window) []const forwards.Own {
        const out = self.arena.allocator().alloc(forwards.Own, self.fwd.children.items.len) catch return &.{};
        var n: usize = 0;
        for (self.fwd.children.items) |ch| if (ch.port) |port| {
            out[n] = .{ .host = ch.host, .session = ch.session, .port = port };
            n += 1;
        };
        return out[0..n];
    }

    /// Whether the window acts on a chord it hears: the palette, which
    /// passes only its own toggle, is shut, and no popover is open (a popover
    /// takes the keys before the window's key controller hears them).
    fn chordsReach(self: *const Window) bool {
        return !self.popovers.takesKeys() and !self.palette.open;
    }

    /// The Go to Tab digits to show now, from the keyboard's held modifiers
    /// and whether a chord would act, read from GTK when asked: only the
    /// active window hears keys.
    fn lit(self: *Window) rows.NumberSet {
        const reach = c.gtk_window_is_active(@ptrCast(self.window)) != 0 and self.chordsReach();
        return rows.lit(&self.keymap, &self.presses, modifiers.held(self.display()), self.keyCtx(), reach);
    }

    fn display(self: *const Window) *c.GdkDisplay {
        return c.gtk_widget_get_display(self.window).?;
    }

    fn showNumbers(self: *Window) void {
        const chrome_palette = self.chrome().chromePalette();
        if (!self.above()) return self.sidebar.update(self.listed, self.lit(), &chrome_palette);
        self.bar.hold(self.popovers.holds(self.bar.session) or (self.palette.open and self.palette.asking == .session));
        self.bar.update(self.listed, self.lit(), &chrome_palette);
    }

    /// A popover that takes the keys opened or closed: the digits follow
    /// it, and one opening dismisses the hover card.
    fn popoverChanged(self: *Window) void {
        if (self.popovers.takesKeys()) self.dismissCard();
        self.lightUploads();
        self.showNumbers();
        self.titleTick();
    }

    fn closeSoon(self: *Window) void {
        if (self.close_source == 0) self.close_source = c.g_idle_add(&closeIdle, self);
    }

    fn closeIdle(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.close_source = 0;
        c.gtk_window_close(@ptrCast(self.window));
        return 0;
    }

    /// GtkApplication lets go of the window (window-removed), before
    /// gtk_window_destroy unrealizes it: the forwards stop, every pane goes
    /// while the widget tree they draw in still stands, and prefs.json
    /// takes the window's last change. The downloads end here, so a partial
    /// file's delete holds the application before it counts its holds again.
    pub fn removed(self: *Window) void {
        self.audio.lines.stopAll();
        self.fwd.stopAll();
        self.tabs.clear();
        self.prefs_save.detach();
        self.dropAll(&self.uploads, null, endUpload, .cancelled);
        self.dropAll(&self.downloads, null, endDownload, null);
        self.dropUpdate();
        self.popovers.unparent();
    }

    fn destroyed(self: *Window) void {
        self.store.want_for = null;
        self.wakes.stop();
        modifiers.unwatch(self.display(), self);
        self.style.deinit(self.display());
        self.stats.stop();
        _ = c.g_signal_handlers_disconnect_matched(@ptrCast(c.adw_style_manager_get_default()), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        _ = c.g_signal_handlers_disconnect_matched(@ptrCast(c.gtk_settings_get_default()), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        self.unwatchConfig();
        if (self.settings) |open| open.close();
        for (self.theme_names.items) |name| self.alloc.free(name);
        self.theme_names.clearAndFree(self.alloc);
        self.menu_choices.deinit(self.alloc);
        g.stopSource(&self.reload_source);
        g.stopSource(&self.start.watch);
        if (self.start.err_fd >= 0) os.close(self.start.err_fd);
        self.start.err_fd = -1;
        if (self.installed_cancel) |held| {
            c.g_cancellable_cancel(held);
            c.g_object_unref(held);
        }
        if (self.installed) |text| self.alloc.free(text);
        self.unrate();
        g.stopSource(&self.hover_source);
        g.stopSource(&self.title_source);
        g.stopSource(&self.close_source);
        g.stopSource(&self.forward_timer);
        g.stopSource(&self.login_timer);
        g.stopSource(&self.audio_timer);
        g.stopSource(&self.palette.settling);
        g.stopSource(&self.update_timer);
        g.stopSource(&self.ages_source);
        g.stopSource(&self.prompt_timer);
        g.stopSource(&self.ask_timer);
        for (self.fwd.children.items) |*ch| {
            g.stopSource(&ch.out_watch);
            g.stopSource(&ch.err_watch);
        }
        self.fwd.stopAll();
        self.audio.deinit();
        for (self.downloaded.items) |d| self.alloc.free(d.path);
        self.downloaded.clearAndFree(self.alloc);
        self.toasts.deinit();
        self.dropInsertPath();
        self.dropUploadsPopover();
        self.uploaded.deinit(self.alloc);
        self.folderEnd();
        self.recents.deinit();
        self.choices.deinit();
        self.update.deinit();
        c.g_cancellable_cancel(self.launches);
        g.unref(self.launches);
        self.tabs.deinit();
        for (self.link_asks.items) |held| held.deinit(self.alloc);
        self.link_asks.clearAndFree(self.alloc);
        self.asks.deinit(self.alloc);
        // Every wait ends with the window: what rex still answers is dropped.
        while (self.waits.count() > 0) self.unwait(self.waits.keys()[self.waits.count() - 1]);
        self.waits.deinit(self.alloc);
        self.ahead.deinit();
        self.closed_on.deinit(self.alloc);
        self.scripts.deinit(self.alloc);
        self.scripts_arena.deinit();
        self.dropReload();
        self.added.deinit(self.alloc);
        self.store.recorded = &.{};
        self.shortcuts.deinit();
        self.shortcut_arena.deinit();
        self.font_sets.deinit();
    }

    fn colorScheme(scheme: config.Scheme) c.AdwColorScheme {
        return switch (scheme) {
            .auto => c.ADW_COLOR_SCHEME_DEFAULT,
            .light => c.ADW_COLOR_SCHEME_FORCE_LIGHT,
            .dark => c.ADW_COLOR_SCHEME_FORCE_DARK,
        };
    }

    /// Watches config.toml, the file it links to, the themes directory, and
    /// the theme files named by a path; GLib watches a missing file through
    /// its directory.
    fn watchConfig(self: *Window) void {
        self.unwatchConfig();
        const dir = self.config_dir orelse return;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = std.fmt.bufPrintSentinel(&buf, "{s}/config.toml", .{dir}, 0) catch return;
        self.watchFile(path, false);
        if (!std.mem.eql(u8, self.cfg.target, path)) self.watchFile(self.cfg.target, false);
        for (self.cfg.paths.items) |file| self.watchFile(std.fmt.bufPrintSentinel(&buf, "{s}", .{file.name}, 0) catch continue, false);
        self.watchFile(std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ dir, themes.dir_name }, 0) catch return, true);
    }

    fn watchFile(self: *Window, path: [:0]const u8, dir: bool) void {
        const file = c.g_file_new_for_path(path.ptr).?;
        defer g.unref(file);
        const monitor = (if (dir) c.g_file_monitor_directory(file, c.G_FILE_MONITOR_WATCH_MOVES, null, null) else c.g_file_monitor_file(file, c.G_FILE_MONITOR_WATCH_MOVES, null, null)) orelse return;
        self.monitors.append(self.alloc, monitor) catch return g.unref(monitor);
        g.connect(monitor, "changed", &configChanged, self);
    }

    fn unwatchConfig(self: *Window) void {
        for (self.monitors.items) |monitor| {
            _ = c.g_signal_handlers_disconnect_matched(@ptrCast(monitor), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
            _ = c.g_file_monitor_cancel(monitor);
            g.unref(monitor);
        }
        self.monitors.clearRetainingCapacity();
    }

    /// A change to a watched file reloads after 100 ms of quiet; a write
    /// in place waits for its done hint.
    fn configChanged(_: *c.GFileMonitor, _: *c.GFile, _: ?*c.GFile, event: c.GFileMonitorEvent, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        switch (event) {
            c.G_FILE_MONITOR_EVENT_CHANGED, c.G_FILE_MONITOR_EVENT_ATTRIBUTE_CHANGED, c.G_FILE_MONITOR_EVENT_PRE_UNMOUNT, c.G_FILE_MONITOR_EVENT_UNMOUNTED => return,
            else => {},
        }
        if (self.reload_source != 0) _ = c.g_source_remove(self.reload_source);
        self.reload_source = c.g_timeout_add(100, &reloadTimer, self);
    }

    fn reloadTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.reload_source = 0;
        const old = watch.main.mark.label(.config, 0);
        defer watch.main.mark.back(old);
        self.reloadNow();
        return 0;
    }

    /// Reads config.toml again on GLib's worker, when desk's Reload says,
    /// and applies it unless it is what is held.
    pub fn reloadNow(self: *Window) void {
        if (self.config_dir != null and self.reload.ask(&self.prefs_save.saver)) self.startLoad();
    }

    const Load = struct { alloc: std.mem.Allocator, dir: []u8, kept: []u8 };

    /// The load in a GTask, given copies: the text the file last held,
    /// which an unreadable file keeps, may be freed meanwhile.
    fn startLoad(self: *Window) void {
        const in = self.alloc.create(Load) catch return self.loadNotStarted();
        in.* = .{ .alloc = self.alloc, .dir = &.{}, .kept = &.{} };
        if (self.alloc.dupe(u8, self.config_dir.?)) |dir| {
            in.dir = dir;
            if (self.alloc.dupe(u8, self.cfg.disk)) |kept| {
                in.kept = kept;
                if (g.inThread(*Load, ?config.Loaded, in, loadConfig, dropLoad, self.launches, loaded, self)) return;
            } else |_| {}
        } else |_| {}
        freeLoad(in);
        self.loadNotStarted();
    }

    fn loadNotStarted(self: *Window) void {
        self.reload.notStarted();
        std.log.warn("config.toml not reloaded: out of memory", .{});
    }

    fn loadConfig(in: *Load) ?config.Loaded {
        defer freeLoad(in);
        return config.load(in.alloc, in.dir, in.kept) catch null;
    }

    fn freeLoad(in: *Load) void {
        in.alloc.free(in.dir);
        in.alloc.free(in.kept);
        in.alloc.destroy(in);
    }

    fn dropLoad(out: ?config.Loaded) void {
        var held = out orelse return;
        held.deinit();
    }

    /// The load's answer: applied when Reload lets it and its hash moved;
    /// then a load owed meanwhile starts.
    fn loaded(ctx: ?*anyopaque, out: ?config.Loaded) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const old = watch.main.mark.label(.config, 0);
        defer watch.main.mark.back(old);
        self.config_reads += 1;
        const apply = self.reload.answered(&self.prefs_save.saver);
        if (out) |next| {
            var held = next;
            if (!apply or held.hash == self.cfg.hash) held.deinit() else self.applyConfig(held);
        } else std.log.warn("config.toml not reloaded: out of memory", .{});
        if (self.reload.next(&self.prefs_save.saver)) self.startLoad();
    }

    /// A write's answer, after the next has started: a failure's toast, as
    /// each file says it, and the shortcuts put back to what their file
    /// holds unless a newer write of it is still to land; landed bytes are
    /// what config.toml or shortcuts.json holds; and a load desk's Reload
    /// owes starts.
    fn written(ctx: ?*anyopaque, p: kept_mod.Put, why: ?[]const u8) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (why) |reason| switch (p.kind) {
            .prefs => {},
            .config, .theme => self.toasts.show(notice.saveFailed(reason)),
            .shortcuts => {
                self.toasts.show(notice.shortcutFailed(reason));
                if (!self.prefs_save.saver.holds(p.path)) {
                    self.shortcuts.entries = self.shortcuts.disk;
                    self.store.setRecorded(self.shortcuts.entries);
                }
            },
            .import => self.importFailed(reason),
        } else if (p.bytes) |bytes| switch (p.kind) {
            .config => self.cfg.disk = self.cfg.arena.allocator().dupe(u8, bytes) catch self.cfg.disk,
            .shortcuts => self.shortcuts.landed(bytes),
            else => {},
        };
        if (self.config_dir != null and self.reload.written(&self.prefs_save.saver, p.kind, why == null)) self.startLoad();
    }

    /// Takes a new load: redoes what it changed, and the rest is read
    /// where it's used at the next draw or post.
    fn applyConfig(self: *Window, next: config.Loaded) void {
        var prev = self.cfg;
        defer prev.deinit();
        self.cfg = next;
        self.store.setLabel(self.cfg.config.label);
        ssh_tunnel.useAgent(self.cfg.config.ssh.agent_socket);
        const redo = config.changes(&prev, &self.cfg);
        if (redo.scheme) c.adw_style_manager_set_color_scheme(c.adw_style_manager_get_default(), colorScheme(self.cfg.config.appearance.scheme));
        if (redo.theme) self.themeChanged();
        self.toasts.place(self.cfg.config.notifications.position);
        self.settleLook();
        if (redo.rows) self.refresh();
        for (self.tabs.terms()) |f| if (f.term) |t| {
            if (self.cfg.config.cursor.shader == .off) t.trail.end();
            if (redo.fonts) t.reloadFonts(self.fontPixels()) else c.gtk_gl_area_queue_render(@ptrCast(t.area));
        };
        self.showProblems();
        self.watchConfig();
        if (self.settings) |open| open.refresh();
        self.config_applies += 1;
    }

    fn reloadConfig(self: *Window) void {
        self.reloadNow();
        self.problems_hash = 0;
        self.showProblems();
        const h = self.store.ownHost() orelse return self.toasts.show(notice.reloadFailed(notice.not_local));
        if (!h.isThisComputer()) return self.toasts.show(notice.reloadFailed(notice.not_local));
        self.endWaits(.reload);
        if (h.isUp()) if (self.callWaiting(h, .reload, "server.config_reload", api.NoArgs{}, null) != null) return;
        var buf: [160]u8 = undefined;
        self.toasts.show(notice.reloadFailed(notice.notConnected(&buf, hosts.shownName(h))));
    }

    /// rex's answer: a failure shows at once; a load waits for the keymap
    /// of that load, asked for now, as an unchanged file sends no
    /// keymap_changed worth fetching.
    fn reloadAnswered(self: *Window, h: *store_mod.Host, o: store_mod.Outcome) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        switch (notice.readReload(arena.allocator(), o.ok(), o.text())) {
            .failed => |why| self.toasts.show(notice.reloadFailed(why)),
            .loaded => {
                self.dropReload();
                self.reload_answer = self.alloc.dupe(u8, o.text()) catch return;
                self.store.fetchKeymap(h);
                self.settleReload();
            },
        }
    }

    fn dropReload(self: *Window) void {
        if (self.reload_answer) |text| self.alloc.free(text);
        self.reload_answer = null;
    }

    fn settleReload(self: *Window) void {
        const text = self.reload_answer orelse return;
        const h = self.store.ownHost() orelse return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const load = switch (notice.readReload(a, true, text)) {
            .loaded => |held| held,
            .failed => return self.dropReload(),
        };
        const held = keymap.problemsOf(a, h.keymap_text);
        const file = held.config orelse return;
        if (file.generation < load.generation) return;
        self.dropReload();
        const lines = notice.initLines(a, load.lines, notice.diagnosticLines(a, self.initDiagnostics(a, h, held)) catch return) catch return;
        if (lines.len == 0) {
            if (self.cfg.problems.items.len == 0) self.toasts.show(notice.reloaded);
            return;
        }
        self.init_hash = notice.linesHash(lines);
        self.toasts.show(notice.fileProblems(a, .config_problems, std.fs.path.basename(file.path), lines, file.exists) catch return);
    }

    /// The keymap's diagnostics, and for the desk's own server the ones its
    /// hosts.list names (rex.host in init.lua) after them, counted together.
    fn initDiagnostics(self: *const Window, a: std.mem.Allocator, h: *store_mod.Host, held: keymap.Problems) []const keymap.Diagnostic {
        if (h != self.store.ownHost()) return held.diagnostics;
        return std.mem.concat(a, keymap.Diagnostic, &.{ held.diagnostics, keymap.hostDiagnostics(a, h.hosts_body) }) catch held.diagnostics;
    }

    /// The shown host's init.lua problems, as its keymap reports them: a
    /// toast when they differ from the last shown, so the same problems
    /// don't reopen a dismissed one, even after a clean keymap between;
    /// none leave an open toast until it is closed. Open
    /// Config File only for the own server's file on this computer.
    fn showInitProblems(self: *Window, h: *store_mod.Host) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const held = keymap.problemsOf(a, h.keymap_text);
        const lines = notice.diagnosticLines(a, self.initDiagnostics(a, h, held)) catch return;
        if (lines.len == 0) return;
        const hash = notice.linesHash(lines);
        if (hash == self.init_hash) return;
        self.init_hash = hash;
        const name = if (held.config) |f| std.fs.path.basename(f.path) else "init.lua";
        const open = held.config != null and held.config.?.exists and h.isThisComputer();
        self.toasts.show(notice.fileProblems(a, .config_problems, name, lines, open) catch return);
    }

    /// Copy Config File Path: the shown host's init.lua, else the desk's
    /// own server's, as its keymap names it.
    fn copyConfigPath(self: *Window) void {
        const h = self.shownHost() orelse self.store.ownHost() orelse return self.toasts.show(notice.no_keymap);
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const file = keymap.problemsOf(arena.allocator(), h.keymap_text).config orelse return self.toasts.show(notice.no_keymap);
        self.setClipboard(file.path);
        self.toasts.show(notice.copiedPath(arena.allocator(), file.path, file.exists) catch return);
    }

    /// Copy Version Info and Copy Debug Info: the report as text on the
    /// clipboard, built from the same snapshot as the stats overlay.
    fn copyAbout(self: *Window, debug: bool) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const versions = a.alloc(about.Version, self.store.hosts.items.len) catch return;
        for (self.store.hosts.items, versions) |h, *out| out.* = .{ .label = h.name, .answer = h.instance.version };
        var gtk: [32]u8 = undefined;
        var adw: [32]u8 = undefined;
        const built: about.Build = .{
            .nom = rex_control.client_version,
            .gtk = std.fmt.bufPrint(&gtk, "{d}.{d}.{d}", .{ c.gtk_get_major_version(), c.gtk_get_minor_version(), c.gtk_get_micro_version() }) catch "",
            .adw = std.fmt.bufPrint(&adw, "{d}.{d}.{d}", .{ c.adw_get_major_version(), c.adw_get_minor_version(), c.adw_get_micro_version() }) catch "",
            .installed = self.installed,
        };
        var out: std.Io.Writer.Allocating = .init(a);
        if (debug) {
            const snap = stats_overlay.snapshot(self, os.monotonicNs(), a) catch return;
            var facts = settings_diagnostics.facts(self, a, settings_diagnostics.usageNow(), null) catch return;
            facts.copied = true;
            const rows_now = health.rows(a, facts) catch return;
            about.debug(&out.writer, a, built, versions, &snap, rows_now) catch return;
        } else about.version(&out.writer, a, built, versions) catch return;
        self.setClipboard(out.written());
        self.toasts.show(if (debug) notice.debug_copied else notice.version_copied);
    }

    fn showsDark() bool {
        return c.adw_style_manager_get_dark(c.adw_style_manager_get_default()) != 0;
    }

    fn restyle(self: *Window) void {
        const colors = self.chrome().chromePalette();
        const panes = self.cfg.config.panes;
        self.style.apply(.{
            .palette = colors,
            .tint = self.cfg.config.appearance.tint,
            .terminal = self.theme.background,
            .sidebar_px = style_mod.sidebarPixels(self.cfg.config.sidebar.text_size.px()),
            .highlight = pane_paint.highlight(&self.theme, colors.accent, panes),
            .inactive_content = panes.inactive_content_opacity,
            .inactive_surface = panes.inactive_surface_opacity,
            .motion_ms = self.animationMs(),
        });
        self.tabs.recolor(colors.quiet);
    }

    fn animationMs(self: *const Window) u32 {
        return self.cfg.config.appearance.animation.ms(g.animationsOn());
    }

    fn settleLook(self: *Window) void {
        const motion_ms = self.animationMs();
        self.tabs.look(motion_ms);
        if (c.adw_application_window_get_content(@ptrCast(self.window))) |outer| g.setClass(outer, "nom-compact", self.cfg.config.panes.style == .compact);
        c.gtk_revealer_set_transition_duration(@ptrCast(self.revealer), motion_ms);
        for ([_]*c.GtkWidget{ self.sidebar.title_row, self.bar.root }) |slides| c.gtk_revealer_set_transition_duration(@ptrCast(slides), motion_ms);
        c.gtk_stack_set_transition_duration(@ptrCast(self.stack), motion_ms);
        self.toasts.motion_ms = motion_ms;
        self.settleLayout();
        self.restyle();
    }

    pub fn settleLayout(self: *Window) void {
        const bar_px: c_int = if (self.above()) tab_bar.height else 0;
        const over = self.cfg.config.sidebar.title_row != .always;
        self.setSidebar();
        self.titleTick();
        g.setClass(c.gtk_revealer_get_child(@ptrCast(self.bar.root)).?, "nom-header-over", over);
        c.gtk_overlay_set_measure_overlay(@ptrCast(c.gtk_widget_get_parent(self.bar.root)), self.bar.root, @intFromBool(self.above()));
        c.gtk_widget_set_margin_top(c.gtk_widget_get_parent(self.stack), if (over) 0 else @max(0, bar_px - @as(c_int, @intFromFloat(self.tabs.gap() / 2))));
        self.toasts.sitBelow(bar_px);
    }

    /// What the chrome is drawn from: the theme showing, or with Tint with
    /// theme off libadwaita's own window, text and blue accent.
    pub fn chrome(self: *const Window) theme.Theme {
        return if (self.cfg.config.appearance.tint) self.theme else theme.Theme.neutral(showsDark());
    }

    /// One person's act on the config family, as desk decided it: its
    /// writes put as one, and what is held after them applied at once, as
    /// the load will read it once they land; null, or why not, for the
    /// caller's toast. A hand edit takes the monitor's path.
    fn keepConfig(self: *Window, act: config.Act) ?[]const u8 {
        if (act.refused) |why| return why;
        const dir = self.config_dir orelse return config.no_dir;
        self.prefs_save.saver.putAct(act.writes) catch return "Out of memory.";
        var next = config.edited(self.alloc, dir, &self.cfg, act.text, act.files) catch return "Out of memory.";
        if (next.hash == self.cfg.hash) next.deinit() else self.applyConfig(next);
        return null;
    }

    /// A setting's new text, from what is held, kept; a refusal's toast.
    fn keepSetting(self: *Window, a: std.mem.Allocator, text: []const u8) void {
        const act = config.settingAct(a, &self.cfg, self.config_dir, text) catch return self.toasts.show(notice.saveFailed("Out of memory."));
        if (self.keepConfig(act)) |why| self.toasts.show(notice.saveFailed(why));
    }

    /// A setting set: its line of config.toml, in place with the rest of the
    /// file as it was.
    pub fn commit(self: *Window, comptime path: []const u8, value: config.Value(path)) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        self.keepSetting(arena.allocator(), config.edit(arena.allocator(), self.cfg.source, path, value) catch return self.toasts.show(notice.saveFailed("Out of memory.")));
    }

    /// Null puts it back at its default: its line taken out.
    pub fn commitText(self: *Window, comptime path: []const u8, text: ?[]const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        self.keepSetting(arena.allocator(), config.editRaw(arena.allocator(), self.cfg.source, path, text) catch return self.toasts.show(notice.saveFailed("Out of memory.")));
    }

    fn setSetting(self: *Window, at: usize, to: desk_settings.To) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        self.keepSetting(arena.allocator(), desk_settings.edit(arena.allocator(), &self.cfg, at, to) catch return self.toasts.show(notice.saveFailed("Out of memory.")));
    }

    fn askSetting(self: *Window, at: usize) void {
        const a = self.arena.allocator();
        const row = desk_settings.rows[at];
        switch (desk_settings.step(a, &self.cfg.config, at) catch return) {
            .values => |list| {
                const placeholder = std.fmt.allocPrint(a, "Select {s}\u{2026}", .{row.name}) catch return;
                self.openPicks(.{ .setting = at }, row.name, list, .{ .placeholder = placeholder, .note = row.subtitle, .ticked = list.ticks, .back = true });
            },
            .typed => |held| self.palette.openText(.{ .setting = at }, row.name, .{ .value = held, .select = true, .note = row.subtitle, .box = .{ .setting = at } }),
            .settings => {
                self.openSettings(null);
                if (self.settings) |open| open.showRow(at);
            },
        }
    }

    /// Settings… (client.settings): the one window, shown again if open.
    fn openSettings(self: *Window, page: ?desk_settings.Page) void {
        if (self.settings) |open| open.present() else self.settings = settings_gui.Settings.open(self);
        if (page) |wanted| if (self.settings) |open| open.selectPage(wanted);
    }

    fn setUpAgents(self: *Window) void {
        self.openSettings(.integrations);
        if (self.settings) |open| if (open.integrations_page) |page| page.setUp();
    }

    pub fn runSkill(self: *Window, which: integrations.Call) bool {
        if (!proc.run(integrations.argv(which), self.launches, &skillRan, self)) return false;
        self.skill_call = which;
        return true;
    }

    fn skillRan(ctx: ?*anyopaque, result: proc.Result) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const which = self.skill_call.?;
        self.skill_call = null;
        if (!result.exited_ok) self.toasts.show(notice.integrationFailed(integrations.failed_title, if (result.err.len > 0) result.err else "rex skill didn't finish."));
        if (self.settings) |open| if (open.integrations_page) |page| page.ran(which, result.exited_ok);
    }

    fn switchAppearance(self: *Window, mode: ?[]const u8) void {
        const to: config.Scheme = if (mode) |named| std.meta.stringToEnum(config.Scheme, named) orelse return else if (showsDark()) .light else .dark;
        self.commit("appearance.scheme", to);
    }

    /// Change Theme…: the themes for the appearance showing, its default
    /// first, the current one ticked.
    fn askThemes(self: *Window) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const light = !showsDark();
        const users = themes.userThemes(a, self.cfg.themes) catch return;
        const list = themes.list(a, users, light) catch return;
        const named = if (light) self.cfg.config.theme.light else self.cfg.config.theme.dark;
        const current = named orelse themes.defaultName(light);
        const items = a.alloc(palette.Item, list.len) catch return;
        const ticks = a.alloc(bool, list.len) catch return;
        for (self.theme_names.items) |held| self.alloc.free(held);
        self.theme_names.clearRetainingCapacity();
        for (list, items, ticks) |entry, *item, *tick| {
            item.* = .{ .title = entry.name, .detail = if (entry.kind == .default) "Default" else "" };
            tick.* = std.mem.eql(u8, entry.name, current);
            self.theme_names.append(self.alloc, self.alloc.dupe(u8, entry.name) catch return) catch return;
        }
        self.palette.openList(.{ .theme = light }, "Theme", items, &.{}, .{ .placeholder = "Select Theme\u{2026}", .ticked = ticks });
    }

    fn themeChosen(self: *Window, light: bool, index: usize) void {
        if (index >= self.theme_names.items.len) return;
        self.selectTheme(light, self.theme_names.items[index]);
    }

    /// Import Theme File: the system's chooser, any file, as Ghostty theme
    /// files have no extension.
    fn importTheme(self: *Window) void {
        const dialog = c.gtk_file_dialog_new();
        defer g.unref(dialog);
        c.gtk_file_dialog_set_title(dialog, "Import Theme File");
        c.gtk_file_dialog_set_accept_label(dialog, "Import");
        c.gtk_file_dialog_open(dialog, @ptrCast(self.window), self.launches, &themeFileChosen, self);
    }

    fn themeFileChosen(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        // GIO answers a cancelled chooser too: _finish says so before the gone window is touched.
        const file = c.gtk_file_dialog_open_finish(@ptrCast(source), res, null) orelse return;
        defer g.unref(file);
        const self: *Window = @ptrCast(@alignCast(data));
        self.importFile(file);
    }

    /// A change to the person's themes, as one act desk decides; null, or
    /// why not, for the caller's toast.
    fn keepThemes(self: *Window, change: config.ThemeChange) ?[]const u8 {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        return self.keepConfig(config.themeAct(arena.allocator(), &self.cfg, self.config_dir, change) catch return "Out of memory.");
    }

    /// A theme kept in themes/, renamed or selected as the change says;
    /// false after a toast saying why not.
    pub fn saveTheme(self: *Window, change: config.ThemeChange) bool {
        const why = self.keepThemes(change) orelse return true;
        self.toasts.show(notice.saveFailed(why));
        return false;
    }

    /// Duplicate Theme: a copy of the person's theme under the next free " Copy" name.
    pub fn duplicateTheme(self: *Window, name: []const u8, copied: theme.Theme) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const users = themes.userThemes(a, self.cfg.themes) catch return;
        const copy = themes.copyName(a, users, name) catch return;
        _ = self.saveTheme(.{ .name = copy, .text = themes.render(a, copied) catch return });
    }

    pub fn selectTheme(self: *Window, light: bool, name: []const u8) void {
        if (light) self.commit("theme.light", name) else self.commit("theme.dark", name);
    }

    /// Import Theme File's read of the chosen file, through GIO, stopping
    /// past 64 KiB; cancelled with the window.
    const Import = struct { win: *Window, alloc: std.mem.Allocator, path: [:0]u8 };

    pub fn importFile(self: *Window, file: *c.GFile) void {
        const path = c.g_file_get_path(file) orelse return;
        defer c.g_free(path);
        const job = self.alloc.create(Import) catch return;
        job.* = .{ .win = self, .alloc = self.alloc, .path = self.alloc.dupeSentinel(u8, std.mem.span(path), 0) catch return self.alloc.destroy(job) };
        c.g_file_load_partial_contents_async(file, self.launches, &readMore, &importRead, job);
    }

    fn readMore(_: [*c]const u8, size: c.goffset, _: c.gpointer) callconv(.c) c.gboolean {
        return @intFromBool(size <= config.max_theme_bytes);
    }

    fn importRead(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: c.gpointer) callconv(.c) void {
        const job: *Import = @ptrCast(@alignCast(data));
        defer {
            job.alloc.free(job.path);
            job.alloc.destroy(job);
        }
        var contents: [*c]u8 = null;
        var len: c.gsize = 0;
        var err: ?*c.GError = null;
        if (c.g_file_load_partial_contents_finish(@ptrCast(source), res, &contents, &len, null, &err) == 0) {
            defer c.g_error_free(err.?);
            if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return;
            return job.win.importFailed(if (readError(err.?)) |known| notice.importReason(known) else std.mem.span(err.?.message));
        }
        defer c.g_free(contents);
        job.win.importBytes(job.path, if (len == 0) "" else contents[0..len]);
    }

    /// GIO's read error as the error today's toast names, or null for
    /// GIO's own words.
    fn readError(err: *c.GError) ?anyerror {
        if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_NOT_FOUND) != 0) return error.FileNotFound;
        if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_PERMISSION_DENIED) != 0) return error.AccessDenied;
        if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_IS_DIRECTORY) != 0) return error.IsDir;
        return null;
    }

    fn importFailed(self: *Window, why: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        self.toasts.show(notice.importFailed(arena.allocator(), why) catch return);
    }

    /// Keeps a Ghostty theme file or an iTerm colour file in the themes
    /// directory under its own name, one act with setting the appearance its
    /// background belongs to.
    fn importBytes(self: *Window, path: []const u8, bytes: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        if (bytes.len > config.max_theme_bytes) return self.importFailed("It is over 64 KiB.");
        const kept_bytes = if (iterm.isIterm(bytes)) iterm.toGhostty(a, bytes) catch |err| return self.importFailed(notice.importReason(err)) else bytes;
        const parsed = theme.Theme.parse(kept_bytes) catch |err| return self.importFailed(notice.importReason(err));
        const name = themes.importName(a, self.cfg.themes, path, kept_bytes) catch return self.importFailed("The file has no name.");
        const light = parsed.isLight();
        if (self.keepThemes(.{ .name = name, .text = kept_bytes, .kind = .import, .light = light })) |why| return self.importFailed(why);
        self.toasts.show(notice.imported(a, name, light) catch return);
    }

    /// The one theme hook: the appearance showing picks the theme, for the
    /// chrome and every terminal.
    fn themeChanged(self: *Window) void {
        self.theme = self.cfg.theme(showsDark());
        self.restyle();
        self.refresh();
        for (self.tabs.terms()) |f| if (f.term) |t| c.gtk_gl_area_queue_render(@ptrCast(t.area));
        if (self.tabsHost()) |h| self.settleThemes(h);
    }

    /// A load's problems show in a toast when they differ from the last
    /// load's, so a followed edit with the same problems doesn't reopen a
    /// dismissed one (Reload Config clears the hash: it always shows); a
    /// clean load leaves an open toast until it is closed. Each line is logged,
    /// as the toast shows only the first.
    fn showProblems(self: *Window) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const lines = notice.configLines(arena.allocator(), self.cfg.problems.items) catch return;
        for (lines) |line| std.log.warn("{s}", .{line});
        const hash = notice.linesHash(lines);
        if (hash == self.problems_hash) return;
        self.problems_hash = hash;
        if (lines.len == 0) return;
        self.toasts.show(notice.fileProblems(arena.allocator(), .config_problems_nom, "config.toml", lines, self.config_dir != null) catch return);
    }

    /// A toast's button was pressed: each domain's toasts answer here by
    /// their key.
    fn toastButton(ctx: *anyopaque, toast: desk_toasts.Toast, id: u32) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        log.line(.main, "toast-button", "key={t} id={d}", .{ toast.key, id });
        switch (toast.key) {
            .link_ask => |serial| return self.answerLink(serial, id),
            .forward => |pid| return self.forwardButton(pid, id),
            .forward_failed => return if (toast.again) |asked| self.startForward(asked),
            .download => |serial| return self.downloadButton(serial, id),
            .upload => |serial| return self.cancelUpload(serial),
            .update => return self.updateButton(id),
            .host_unreachable => |handle| {
                if (id != 1) return;
                if (self.store.host(handle)) |held| self.store.retry(held);
            },
            .host_waiting => |handle| return self.showWait(self.store.host(handle) orelse return),
            else => {},
        }
        if (id != notice.open_file) return;
        switch (toast.key) {
            .config_problems_nom, .shortcuts_problems => {
                const dir = self.config_dir orelse return;
                var buf: [std.fs.max_path_bytes]u8 = undefined;
                const name = if (toast.key == .config_problems_nom) "config.toml" else shortcuts_mod.file_name;
                self.openFile(std.fmt.bufPrintSentinel(&buf, "{s}/{s}", .{ dir, name }, 0) catch return);
            },
            .config_problems => {
                const h = self.store.ownHost() orelse return;
                var arena = std.heap.ArenaAllocator.init(self.alloc);
                defer arena.deinit();
                const file = keymap.problemsOf(arena.allocator(), h.keymap_text).config orelse return;
                self.openFile(arena.allocator().dupeSentinel(u8, file.path, 0) catch return);
            },
            else => {},
        }
    }

    fn openFile(self: *Window, path: [:0]const u8) void {
        self.opener.file(self.opener.ctx, self, path);
    }

    fn launchFile(_: ?*anyopaque, self: *Window, path: [:0]const u8) void {
        const file = c.g_file_new_for_path(path.ptr).?;
        defer g.unref(file);
        const launcher = c.gtk_file_launcher_new(file).?;
        defer g.unref(launcher);
        c.gtk_file_launcher_launch(launcher, @ptrCast(self.window), null, null, null);
    }

    /// A ctrl+click on a link in a pane: desk decides whether it opens, asks,
    /// goes to transfer or is refused. The log keeps the decision, never
    /// the URL.
    fn termLink(ctx: *anyopaque, w: *TerminalWidget, url: []const u8) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const local = self.blockIsLocal(w.pane.session, w.pane.block);
        const decision = links.decide(url, local, self.cfg.config.links.open_apps, self.choices.trusted.items);
        log.line(.main, "link", "decision={t} local={d}", .{ decision, @intFromBool(local) });
        switch (decision) {
            .open => self.openLink(url),
            .ask => self.askLink(url),
            .forward => self.forwardLink(self.tabsHost() orelse return, w.pane.session, url),
            .download => self.startDownload(self.tabsHost() orelse return, w.pane.session, w.pane.block, url),
            .refuse_file, .refuse_apps => self.toasts.show(links.refused(decision).?),
        }
    }

    /// Whether a block is on this computer: its host_id is that of a server
    /// nom reaches over a unix socket.
    fn blockIsLocal(self: *const Window, s: api.SessionId, b: api.BlockId) bool {
        var ids: [16][]const u8 = undefined;
        var n: usize = 0;
        var block_host: []const u8 = "";
        for (self.store.hosts.items) |h| {
            if (h.isUp() and h.dialTry() == .unix and n < ids.len) {
                ids[n] = h.host_id;
                n += 1;
            }
            if (h.heldBlock(s, b)) |held| block_host = held.host_id;
        }
        return links.onThisComputer(block_host, ids[0..n]);
    }

    fn openLink(self: *Window, url: []const u8) void {
        const z = links.uri(self.alloc, url) catch return;
        defer self.alloc.free(z);
        self.opener.open(self.opener.ctx, self, z);
    }

    /// Holds the link for its answer, and asks "Open link in <app>?" once
    /// its scheme's app is found.
    fn askLink(self: *Window, url: []const u8) void {
        const scheme = links.schemeOf(url) orelse "";
        if (self.link_asks.items.len == max_link_asks) {
            const old = self.link_asks.orderedRemove(0);
            self.toasts.dismiss(.{ .link_ask = old.serial });
            old.deinit(self.alloc);
        }
        self.link_serial += 1;
        const held: LinkAsk = .{
            .serial = self.link_serial,
            .url = self.alloc.dupe(u8, url) catch return,
            .scheme = self.alloc.dupeSentinel(u8, scheme, 0) catch return,
        };
        self.link_asks.append(self.alloc, held) catch return held.deinit(self.alloc);
        self.opener.app(self.opener.ctx, self, held.scheme, held.serial);
    }

    /// The held ask's app, found or not: its toast names it. An ask let go
    /// meanwhile shows nothing.
    pub fn linkApp(self: *Window, serial: u64, app: ?LinkApp) void {
        const held = for (self.link_asks.items) |*held| {
            if (held.serial == serial) break held;
        } else return;
        if (app) |found| held.app = self.alloc.dupe(u8, found.id) catch return;
        var buf: [160]u8 = undefined;
        const name: ?[]const u8 = if (app) |x| if (x.name.len > 0) x.name else null else null;
        self.toasts.show(links.ask(held.serial, name, held.url, &buf));
    }

    /// The ask's Open, or Always Open, which first trusts its scheme.
    fn answerLink(self: *Window, serial: u64, id: u32) void {
        const i = for (self.link_asks.items, 0..) |held, i| {
            if (held.serial == serial) break i;
        } else return;
        const held = self.link_asks.orderedRemove(i);
        defer held.deinit(self.alloc);
        if (id == links.always_open) self.choices.trust(held.scheme, held.app);
        self.openLink(held.url);
    }

    fn launchUri(_: ?*anyopaque, self: *Window, uri: [:0]const u8) void {
        const launcher = c.gtk_uri_launcher_new(uri.ptr).?;
        defer g.unref(launcher);
        c.gtk_uri_launcher_launch(launcher, @ptrCast(self.window), self.launches, &launched, self);
    }

    /// A launch the system couldn't make says so; one the person dismissed,
    /// or cancelled as the window went, says nothing.
    fn launched(source: ?*c.GObject, result: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        var err: ?*c.GError = null;
        if (c.gtk_uri_launcher_launch_finish(@ptrCast(source), result, &err) != 0) return;
        const e = err orelse return;
        defer c.g_error_free(e);
        if (c.g_error_matches(e, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0 or c.g_error_matches(e, c.gtk_dialog_error_quark(), c.GTK_DIALOG_ERROR_DISMISSED) != 0) return;
        const self: *Window = @ptrCast(@alignCast(data));
        log.line(.main, "link-failed", "code={d}", .{e.code});
        self.toasts.show(links.launch_failed);
    }

    /// GIO's lookup, on its worker and cancelled with the window. GIO
    /// refuses an empty scheme without an answer: that one has no app.
    fn defaultApp(_: ?*anyopaque, self: *Window, scheme: [:0]const u8, serial: u64) void {
        if (scheme.len == 0) return self.linkApp(serial, null);
        const job = self.alloc.create(AppJob) catch return self.linkApp(serial, null);
        job.* = .{ .alloc = self.alloc, .win = self, .serial = serial };
        c.g_app_info_get_default_for_uri_scheme_async(scheme.ptr, self.launches, &appFound, job);
    }

    const AppJob = struct { alloc: std.mem.Allocator, win: *Window, serial: u64 };

    /// GIO's answer: nothing once the window has gone.
    fn appFound(_: ?*c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const job: *AppJob = @ptrCast(@alignCast(data));
        const win, const serial = .{ job.win, job.serial };
        job.alloc.destroy(job);
        var err: ?*c.GError = null;
        const info = c.g_app_info_get_default_for_uri_scheme_finish(res, &err);
        if (err) |e| {
            defer c.g_error_free(e);
            if (c.g_error_matches(e, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return;
        }
        const found = info orelse return win.linkApp(serial, null);
        defer g.unref(found);
        const name: [*c]const u8 = c.g_app_info_get_display_name(found);
        const id: [*c]const u8 = c.g_app_info_get_id(found);
        win.linkApp(serial, .{ .name = if (name != null) std.mem.span(name) else "", .id = if (id != null) std.mem.span(id) else "" });
    }

    fn nowMs(ctx: *anyopaque) u64 {
        const self: *Window = @ptrCast(@alignCast(ctx));
        return self.store.now() / std.time.ns_per_ms;
    }

    fn dismissChord(ctx: *anyopaque, buf: []u8) []const u8 {
        const self: *Window = @ptrCast(@alignCast(ctx));
        return self.keymap.chordOf("client.notice.dismiss", buf);
    }

    /// Only the tab area's host's tickets are read: another host's are
    /// dropped, its panes gone with the tab area (Store.keepTicketsOf).
    fn servePanes(self: *Window) void {
        self.store.keepTicketsOf(self.tabs.host);
        const h = self.tabsHost() orelse return;
        for (h.tickets.items) |t| {
            const frame = self.tabs.frames.get(t.block) orelse {
                log.line(h.who(), "ticket-dropped", "block={f} why=no-pane", .{t.block});
                continue;
            };
            const term = frame.term orelse {
                log.line(h.who(), "ticket-dropped", "block={f} why=no-terminal", .{t.block});
                continue;
            };
            term.pane.stats.stamp(if (t.ticket != null) .connect_answered else .connect_failed, t.rx_ns);
            term.pane.send(.{ .ticket = t.ticket });
            if (t.ticket != null) term.pane.stats.step(.ticket_delivered, os.monotonicNs(), "", .{});
        }
        h.tickets.clearRetainingCapacity();
        for (self.tabs.terms()) |f| {
            const term = f.term orelse continue;
            const pane = term.pane;
            if (h.isUp()) if (pane.takeWant()) |want| switch (want) {
                .resumption => pane.send(.resumption),
                .ticket => if (h.takeReady(pane.block)) |ticket| {
                    pane.send(.{ .ticket = ticket });
                    pane.stats.step(.ticket_delivered, os.monotonicNs(), "from=bootstrap", .{});
                } else {
                    const asked = h.callWith("data.connect", .{ .session_id = pane.session, .block_id = pane.block, .data_ref_id = "terminal", .subprotocol = rex_data.data_subprotocol }, .{ .ticket = pane.block });
                    if (asked != null) {
                        pane.stats.step(.connect_asked, os.monotonicNs(), "", .{});
                        pane.thread.poke();
                    } else {
                        pane.stats.step(.connect_failed, os.monotonicNs(), "why=not-sent", .{});
                        pane.send(.{ .ticket = null });
                    }
                },
            };
            if (pane.takeCopied()) |got| {
                defer self.alloc.free(got.text);
                if (got.to.clipboard) self.setClipboard(got.text);
                if (got.to.clipboard and self.cfg.config.selection.animate) term.shine();
                if (got.to.primary) self.putText(c.gdk_display_get_primary_clipboard(self.display()).?, got.text);
            }
            if (pane.takeDropped()) h.streamDropped();
            if (pane.takeChecked()) |got| self.stats.nomChecked(pane.block, got);
            if (pane.takeClipQuery()) |q| self.clipAsked(h, pane.session, pane.block, q);
            f.setExited(term.exited());
            f.find.show();
            self.settleCopy(f, term);
            settleAvailability(h, term);
            settleNotice(f, h, self.start.state);
            self.settleSized(f, h);
            f.header.setTint(term.tint);
            term.refresh();
            if (h.isUp()) self.settleSize(h, term);
        }
        self.settleDropped(h);
        self.settleThemes(h);
    }

    fn settleDropped(self: *Window, h: *store_mod.Host) void {
        const dropped = self.dropped orelse return;
        const v = h.view(self.place.session orelse return) orelse return;
        const f = self.tabs.frames.get(dropped.block) orelse {
            self.dropped = null;
            return;
        };
        const placed = if (f.term) |t| t.why == null else true;
        const answer = if (f.term) |t| t.size_answer else .ok;
        if (!dropped.due(v.revision, placed, answer)) return;
        self.dropped = null;
        self.take(dropped.block);
    }

    fn settleAvailability(h: *const store_mod.Host, term: *TerminalWidget) void {
        if (!h.isUp()) return;
        const now = unavailable(h, term.pane);
        if (now) {
            term.size_sent = null;
            term.size_answer = .failed;
            term.theme_sent = null;
        } else if (term.was_unavailable and !term.pane.stats.stream_open.load(.monotonic)) term.pane.send(.{ .retry = .woke });
        term.was_unavailable = now;
    }

    fn unavailable(h: *const store_mod.Host, pane: *const Pane) bool {
        const held = h.heldBlock(pane.session, pane.block) orelse return false;
        return held.availability != null;
    }

    fn settleNotice(f: anytype, h: *const store_mod.Host, start: hosts.Start) void {
        if (f.keyed) return;
        const pane = (f.term orelse return).pane;
        var words: plugins.Words = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&words);
        const open = pane.stats.stream_open.load(.monotonic);
        const down = if (h.isUp()) plugins.notice(fixed.allocator(), h, pane.session, pane.block) catch return else null;
        const want = down orelse hosts.paneNotice(fixed.allocator(), h, addressOf(h), start, open, pane.stats.connects.load(.monotonic) > 0, pane.stats.stream_ended.load(.monotonic)) catch return;
        const shown = f.pill.marked("nom-pill-notice");
        const said = want orelse return if (shown) f.pill.hide();
        if (shown and f.pill.marked("nom-pill-restart") == (said.restart != null) and std.mem.eql(u8, f.pill.nameText() orelse "", said.name) and std.mem.eql(u8, f.pill.tipText() orelse "", said.tooltip orelse "")) return;
        const name: pill.Segment = .{ .text = said.name, .style = .name };
        if (said.restart != null) {
            f.pill.click = .{ .ctx = f, .func = restartPlugin };
            f.pill.set(&.{ name, .{ .text = "Restart", .style = .button } }, .bottom_centre);
            f.pill.mark("nom-pill-restart");
        } else f.pill.set(&.{name}, .bottom_centre);
        f.pill.mark("nom-pill-notice");
        if (said.tooltip) |tooltip| f.pill.tip(tooltip);
    }

    fn restartPlugin(ctx: *anyopaque) void {
        const f: *@import("tab_area.zig").Frame = @ptrCast(@alignCast(ctx));
        const self: *Window = @ptrCast(@alignCast(f.area.calls.ctx));
        const h = self.tabsHost() orelse return;
        const pane = (f.term orelse return).pane;
        for (self.waits.values()) |w| if (w == .restart and w.restart.eql(pane.block)) return;
        var words: plugins.Words = undefined;
        var fixed = std.heap.FixedBufferAllocator.init(&words);
        const said = (plugins.notice(fixed.allocator(), h, pane.session, pane.block) catch return) orelse return;
        _ = self.callWaiting(h, .{ .restart = pane.block }, "server.plugin_restart", .{ .name = said.restart orelse return }, .pane);
    }

    /// Sends the desk's theme with set_theme to each pane not yet sent it as
    /// this client, so programs that ask for colours get nom's.
    fn settleThemes(self: *Window, h: *store_mod.Host) void {
        const me = h.client_id orelse return;
        const now: Sent(u64) = .{ .client = me, .value = theme.fingerprint(self.theme) };
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        var args: ?theme.SetTheme = null;
        for (self.tabs.terms()) |f| {
            const t = f.term orelse continue;
            if (unavailable(h, t.pane) or Sent(u64).due(t.theme_sent, now) == null) continue;
            const sent = args orelse (theme.setThemeArgs(arena.allocator(), self.theme) catch return);
            args = sent;
            if (h.screenCall("set_theme", t.pane.session, t.pane.block, sent, .none) != null) t.theme_sent = now;
        }
    }

    fn showTab(self: *Window) void {
        const h = self.shownHost() orelse return self.clearTab();
        const s = self.place.session orelse {
            if (h.isUp()) self.clearTab();
            return;
        };
        const v = (if (h.isUp()) h.view(s) else null) orelse {
            // The shown session's panes wait out a down or a view on its
            // way; another session's go in the turn the place leaves it, as
            // the tab area draws only the shown place. The status
            // page then says why a down host shows no tab.
            if (!self.tabs.showsOnly(h.handle, s)) self.clearTab();
            return;
        };
        if (self.leaving(v)) return;
        const w = self.place.tab(v) orelse return self.clearTab();
        const win = v.window(w) orelse return self.clearTab();
        const p = layout.plan(self.arena.allocator(), win) catch return;
        pointer.Asked.seen(&self.asked, s, v.revision);
        self.tabs.update(h, p, win.focused_block_id, self.cfg.config.titles.prefer_generated, s, w, v.revision);
        self.showMinimized(h, win);
        if (h.client_id) |me| if (h.joined) |at| if (at.eql(s)) self.claimTab(h, s, win, me);
        self.payOwed();
    }

    fn evenTabs(self: *Window) void {
        for (self.store.hosts.items) |h| if (!awaitsPanes(h)) for (h.views.keys(), h.views.values()) |s, slot| {
            const held = slot.held orelse continue;
            const shown = self.place.isShown(h.key, s);
            if (shown and !h.isUp()) _ = self.place.watches(null);
            if ((shown and self.tabs.dragging != null) or self.place.behind(s, if (h.isUp()) held.view.revision else 0)) continue;
            defer held.settle(self.store.alloc);
            defer self.place.oweNone(s);
            const tab = if (shown and std.meta.eql(h.joined, s)) self.place.tab(&held.view) else null;
            const watched = shown and self.place.watches(tab);
            const before = held.before orelse continue;
            for (held.view.windowList()) |*win| {
                const w = win.window_id orelse continue;
                const mine = self.place.owes(w);
                if (mine or (watched and tab.?.eql(w))) self.evenTab(h, s, win, before.view.window(w) orelse if (mine) &.{} else continue, mine) catch {};
            }
        };
    }

    fn awaitsPanes(h: *const store_mod.Host) bool {
        for ([_][]const u8{ "block.close", "session.float_block", "session.move_block", "session.new_split", "session.open_items", "session.resize_pane" }) |method| if (h.awaits(method)) return true;
        return false;
    }

    fn evenTab(self: *Window, h: *store_mod.Host, s: api.SessionId, win: *const api.Window, was: *const api.Window, mine: bool) !void {
        const a = self.arena.allocator();
        const new = try self.place.newPanes(a, win, was) orelse if (mine) &.{} else return;
        const joins = try layout.joined(a, win, new);
        const evens = mine or for (joins) |j| {
            if (sizedHere(h, s, j.beside)) break true;
        } else joins.len == 0 and sizedHere(h, s, win.focused_block_id orelse return);
        if (!evens or !self.cfg.config.panes.autobalance) return;
        const moved = self.balance(h, s, win, was, new);
        if (mine or win.zoomed_block_id != null or win.tiled_zoomed_block_id != null) return;
        for (joins) |j| if (j.lostRatio(moved)) return self.toasts.show(notice.evened);
    }

    fn sizedHere(h: *const store_mod.Host, s: api.SessionId, b: api.BlockId) bool {
        return (ownerOf(h, s, b) orelse return true).eql(h.client_id orelse return false);
    }

    fn claimTab(self: *Window, h: *store_mod.Host, s: api.SessionId, win: *const api.Window, me: api.ClientId) void {
        const claimed = self.claim.shown(self.arena.allocator(), s, win, me, h.link.up_gen) catch return;
        if (claimed.ids.len == 0) return;
        if (h.callWith("session.own_block", .{ .session_id = s, .block_ids = claimed.ids, .mode = @tagName(claimed.mode) }, .none) != null) log.line(h.who(), "claim", "session={f} window={?f} mode={s} blocks={d}", .{ s, win.window_id, @tagName(claimed.mode), claimed.ids.len });
    }

    fn clearTab(self: *Window) void {
        self.tabs.clear();
        self.showMinimized(null, null);
    }

    /// Each minimized float waits as a chip at the tab's bottom right: its
    /// first block's title, cut at 160 px, and the
    /// tooltip "Show <title>" with Minimize Floating Window's chord.
    fn showMinimized(self: *Window, h: ?*store_mod.Host, win: ?*const api.Window) void {
        var ids: std.ArrayList(api.LayerId) = .empty;
        const arena = self.arena.allocator();
        if (win) |held| for (held.layerList()) |layer| if (layer.minimized()) {
            ids.append(arena, layer.layer_id orelse continue) catch return;
        };
        if (ids.items.len == self.minimized.items.len) same: {
            for (ids.items, self.minimized.items) |x, y| if (!x.eql(y)) break :same;
            return;
        }
        self.minimized.clearRetainingCapacity();
        self.minimized.appendSlice(self.alloc, ids.items) catch return;
        const chips = self.tabs.chips;
        while (c.gtk_widget_get_first_child(chips)) |child| c.gtk_box_remove(@ptrCast(chips), child);
        var chord: [48]u8 = undefined;
        const keys_text = self.keymap.chordOf(actions.spec(.minimize_floating).name, &chord);
        for (ids.items, 0..) |id, i| {
            const layer = for (win.?.layerList()) |*l| {
                if (l.layer_id != null and l.layer_id.?.eql(id)) break l;
            } else continue;
            const blocks = layer.blockList();
            var buf: title_mod.Buf = undefined;
            var dir_buf: title_mod.Buf = undefined;
            const text = if (blocks.len == 0) "Floating" else title_mod.pane(&blocks[0], if (blocks[0].block_id) |b| h.?.factsOf(b) else null, self.cfg.config.titles.prefer_generated, &buf, &dir_buf).name;
            const label = c.gtk_label_new((arena.dupeSentinel(u8, text, 0) catch continue).ptr).?;
            c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
            const cut = c.adw_clamp_new().?;
            c.adw_clamp_set_maximum_size(@ptrCast(cut), 160);
            c.adw_clamp_set_child(@ptrCast(cut), label);
            const b = c.gtk_button_new().?;
            c.gtk_button_set_child(@ptrCast(b), cut);
            c.gtk_widget_add_css_class(b, "osd");
            c.gtk_widget_set_focus_on_click(b, 0);
            const tip = std.fmt.allocPrintSentinel(arena, "Show {s}  {s}", .{ text, keys_text }, 0) catch continue;
            c.gtk_widget_set_tooltip_text(b, tip.ptr);
            c.g_object_set_data(@ptrCast(b), "nom-layer", @ptrFromInt(i + 1));
            g.connect(b, "clicked", &layerClicked, self);
            c.gtk_box_append(@ptrCast(chips), b);
        }
    }

    fn layerClicked(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        const i = @intFromPtr(c.g_object_get_data(@ptrCast(button), "nom-layer")) -% 1;
        if (i >= self.minimized.items.len) return;
        const at = self.here() orelse return;
        _ = at.h.callWith("session.set_layer_state", .{ .session_id = at.s, .layer_id = self.minimized.items[i], .state = "normal", .focus = true }, .{ .act = .pane });
    }

    fn makeTerminal(ctx: *anyopaque, b: api.BlockId) ?*TerminalWidget {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.shownHost() orelse {
            log.line(.main, "pane-failed", "block={f} why=no-shown-host", .{b});
            return null;
        };
        const s = self.place.session orelse {
            log.line(h.who(), "pane-failed", "block={f} why=no-session", .{b});
            return null;
        };
        const pane = Pane.create(self.alloc, s, b, h.dialTry(), self.store.wake, h.name, self.frameMs(), self.store.waits_ms) catch |err| {
            log.line(h.who(), "pane-failed", "block={f} err={t}", .{ b, err });
            return null;
        };
        return TerminalWidget.create(self.alloc, pane, .{ .ctx = self, .key = termKey, .grid = termGrid, .pressed = termPressed, .pointer = termPointer, .focus = termFocus, .search = termSearch, .link = termLink, .lift = termLift, .takes = termTakes, .dropped = termDropped, .settle = termSettle }, &self.theme, &self.cfg.config, &self.font_sets, self.fontPixels(), @intCast(@max(c.gtk_widget_get_scale_factor(self.window), 1))) catch |err| {
            log.line(.{ .pane = pane.stats.serial }, "pane-failed", "block={f} err={t}", .{ b, err });
            pane.destroy();
            return null;
        };
    }

    fn followRate(self: *Window) void {
        const monitor = c.gdk_display_get_monitor_at_surface(c.gtk_widget_get_display(self.window), c.gtk_native_get_surface(@ptrCast(self.window)).?);
        if (monitor != self.rated) {
            self.unrate();
            self.rated = if (monitor) |m| g.ref(m) else null;
            if (self.rated) |m| g.connect(m, "notify::refresh-rate", g.bind3(Window, Window.followRate), self);
        }
        const ms = self.frameMs();
        for (self.tabs.terms()) |f| if (f.term) |t| t.pane.frame_ms.store(ms, .monotonic);
    }

    fn unrate(self: *Window) void {
        const monitor = self.rated orelse return;
        _ = c.g_signal_handlers_disconnect_matched(@ptrCast(monitor), c.G_SIGNAL_MATCH_DATA, 0, 0, null, null, self);
        g.unref(monitor);
        self.rated = null;
    }

    /// A pane's frame, the bound on its drain, in ms rounded up so a drain
    /// runs at least a frame: from the refresh rate of the monitor the window
    /// is on. A monitor that gives no rate (sway's headless outputs give none
    /// unless set) leaves GDK's frame clock's refresh interval: its history's,
    /// else GDK's own 1/60 s. The window is presented before it shows a pane,
    /// so it has its surface.
    fn frameMs(self: *Window) i64 {
        const surface = c.gtk_native_get_surface(@ptrCast(self.window)).?;
        const monitor = c.gdk_display_get_monitor_at_surface(c.gtk_widget_get_display(self.window), surface);
        const mhz: i64 = if (monitor) |m| c.gdk_monitor_get_refresh_rate(m) else 0;
        if (mhz > 0) return @divCeil(1_000_000, mhz);
        var interval_us: i64 = 0;
        c.gdk_frame_clock_get_refresh_info(c.gdk_surface_get_frame_clock(surface), 0, &interval_us, null);
        return @divCeil(interval_us, std.time.us_per_ms);
    }

    // No field keeps a host itself: the store frees a host at the next
    // Store.pump after it leaves rex's list (Store.gone), so what outlives a
    // call keeps its handle and finds the host through store.host.
    // The walk stops at *anyopaque: what GLib, GDK and GStreamer hold as user
    // data, and no field of Window reaches, is walked here too.
    comptime {
        const app = @import("application.zig");
        for (.{ Window, Load, Import, AppJob, ClipAnswer, Inserting, Making, upload_paste.Read, @import("settings_themes.zig").Editor, app.App, app.StorePump, save_mod.Source, proc.Job, proc.Stoppable, sound.Sound }) |T| {
            if (store_mod.holdsNoHost(T)) |path| @compileError(@typeName(T) ++ " keeps a host at " ++ path);
        }
    }

    /// A press on a pane: a float behind another comes to the front first.
    fn focusBlock(ctx: *anyopaque, b: api.BlockId) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (self.follow) |*f| f.open = false;
        self.history.moved();
        self.syncHistory();
        self.take(b);
        if (self.here()) |at| if (at.win.layerOf(b)) |l| if (float.raises(at.win, l)) {
            _ = at.h.callWith("session.raise_layer", .{ .session_id = at.s, .layer_id = l.layer_id }, .none);
        };
        if (self.tabs.focused) |f| if (f.eql(b)) return;
        const h = self.tabsHost() orelse return;
        const s = self.place.session orelse return;
        _ = h.callWith("session.focus_block", .{ .session_id = s, .block_id = b }, .none);
    }

    /// The pointer moved onto a pane with Focus Follows Mouse on: the pane
    /// has the focus, and takes nothing (motion is no act of the person's
    /// that takes a block), nor raises a float.
    fn hoverBlock(ctx: *anyopaque, b: api.BlockId) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (!pointer.Asked.asks(self.asked, b)) return;
        self.history.moved();
        const h = self.tabsHost() orelse return;
        const s = self.place.session orelse return;
        self.endWaits(.hover);
        _ = self.callWaiting(h, .{ .hover = b }, "session.focus_block", .{ .session_id = s, .block_id = b }, null) orelse return;
        self.asked = .{ .session = s, .block = b };
    }

    fn dropPane(ctx: *anyopaque, b: api.BlockId, anchor: api.BlockId, side: layout.Drop) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const at = self.here() orelse return;
        if (!layout.dropChanges(at.win, b, anchor, side)) return;
        const along = if (side == .left or side == .right) "horizontal" else "vertical";
        const beside = if (side == .right or side == .down) "after" else "before";
        const waits: Wait = .{ .dropped = .{ .block = b, .session = at.s, .window = at.win.window_id } };
        const asked = if (side == .middle)
            self.callWaiting(at.h, waits, "session.swap_blocks", .{ .session_id = at.s, .block_id = b, .other_block_id = anchor }, .pane)
        else
            self.callWaiting(at.h, waits, "session.move_block", .{ .session_id = at.s, .block_id = b, .anchor_block_id = anchor, .direction = along, .side = beside }, .pane);
        if (asked == null) return;
        self.dropped = .{ .block = b };
        self.tabs.top = b;
    }

    fn dropAnswered(self: *Window, b: api.BlockId, revision: ?u64) void {
        const dropped = if (self.dropped) |*held| held else return;
        if (!dropped.block.eql(b)) return;
        dropped.revision = revision orelse {
            self.dropped = null;
            self.tabs.top = null;
            return self.take(b);
        };
    }

    /// The chips were dragged to a corner: Minimized Floating Windows keeps it.
    fn cornerChosen(ctx: *anyopaque, corner: config.Corner) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.commit("panes.minimized_corner", corner);
    }

    fn moveLayer(ctx: *anyopaque, layer: api.LayerId, bounds: float.Bounds) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const at = self.here() orelse return;
        _ = at.h.callWith("session.resize_layer", .{ .session_id = at.s, .layer_id = layer, .bounds = bounds }, .none);
    }

    fn resizePane(ctx: *anyopaque, call: layout.Ask, d: layout.Divider, ratio: f64) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const at = self.here() orelse return self.tabs.resizeAnswered(call, null);
        if (self.callWaiting(at.h, .{ .resized = call }, "session.resize_pane", ResizePane.of(at.s, .{ .vertical = d.vertical, .before = d.before, .after = d.after, .ratio = ratio, .split = d.split }), null) == null) self.tabs.resizeAnswered(call, null);
    }

    fn dividerLetGo(ctx: *anyopaque) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.refresh();
    }

    const ResizePane = struct {
        session_id: api.SessionId,
        direction: []const u8,
        before_block_id: api.BlockId,
        after_block_id: api.BlockId,
        ratio: f64,

        fn of(s: api.SessionId, r: layout.Resize) ResizePane {
            return .{ .session_id = s, .direction = if (r.vertical) "vertical" else "horizontal", .before_block_id = r.before, .after_block_id = r.after, .ratio = r.ratio };
        }
    };

    fn resize(h: *store_mod.Host, s: api.SessionId, r: layout.Resize) void {
        _ = h.callWith("session.resize_pane", ResizePane.of(s, r), .none);
    }

    fn balance(self: *Window, h: *store_mod.Host, s: api.SessionId, win: *const api.Window, was: ?*const api.Window, new: []const api.BlockId) []const layout.Resize {
        const moved = layout.balance(self.arena.allocator(), win, was, new) catch return &.{};
        for (moved) |r| _ = self.callWaiting(h, .{ .owing = .{ .session = s, .windows = .{ win.window_id, null } } }, "session.resize_pane", ResizePane.of(s, r), null);
        return moved;
    }

    /// Sends a pane act that opens or closes panes in the tabs; with
    /// Autobalance on, its answer owes them a balance.
    fn callOwing(self: *Window, h: *store_mod.Host, method: []const u8, args: anytype, s: api.SessionId, windows: [2]?api.WindowId, follow: bool) void {
        const waits: Wait = if (self.cfg.config.panes.autobalance) .{ .owing = .{ .session = s, .windows = windows } } else .follow;
        const owner = self.callWaiting(h, waits, method, args, .pane) orelse return;
        if (follow) self.followOn(h, owner, s, true, true);
    }

    fn owe(self: *Window, s: api.SessionId, windows: [2]?api.WindowId, answer: []const u8) void {
        const rev = api.parse(api.Revision, self.arena.allocator(), answer) catch return;
        for (windows) |w| self.place.owe(s, w, rev.revision);
    }

    fn termKey(ctx: *anyopaque, w: *TerminalWidget, event: keys.KeyEvent) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.tabsHost() orelse return;
        // The press that ends a sequence carries the keys before it.
        const forwarded = if (event.action != .release and !keys.isModifier(event.key)) self.forwarded else null;
        if (forwarded != null) self.forwarded = null;
        if (self.ahead.takesKey(self.typesAhead(), event, forwarded) catch return) return self.settleFollow();
        if (!h.isUp() or unavailable(h, w.pane)) {
            if (event.action == .press and !keys.isModifier(event.key)) c.gtk_widget_error_bell(w.area);
            return;
        }
        // A modifier alone, as one held for Go to Tab's digits, goes on to
        // rex but is no act of the person's: it takes nothing, sees nothing
        // and leaves the selection. Any other key ends the selection, as
        // Ghostty's selection-clear-on-typing does; a chord nom runs never
        // comes here.
        if (event.action != .release and !keys.isModifier(event.key)) {
            self.take(w.pane.block);
            self.typedIn(h, w.pane.block);
            w.pane.send(.clear_selection);
        }
        self.sendKey(.{ .host = h.handle, .session = w.pane.session, .block = w.pane.block }, event, forwarded);
    }

    pub fn sendKey(self: *Window, to: Target, event: keys.KeyEvent, forwarded: ?press.Forward) void {
        const h = self.store.host(to.host) orelse return;
        if (event.action != .release and !keys.isModifier(event.key)) {
            self.store.typedIn(h, to.block);
            if (!event.composing) self.followLive(to.block);
        }
        const prefix = if (forwarded) |f| if (f.prefix.len > 0) f.prefix else null else null;
        const payload = keys.clientKey(self.alloc, to.session, to.block, event, prefix) catch return;
        defer self.alloc.free(payload);
        if (event.action == .release) {
            _ = h.call("client.key", payload, .none);
            return;
        }
        var label: [48]u8 = undefined;
        _ = h.call("client.key", payload, .{ .key = .of(to.session, keymap.eventLabel(prefix, event, &label), forwarded != null and forwarded.?.lua) });
    }

    fn followLive(self: *Window, b: api.BlockId) void {
        if (self.tabs.frames.get(b)) |f| if (f.term) |t| t.followLive();
    }

    fn typesAhead(self: *const Window) bool {
        return if (self.follow) |f| f.open and !f.left and self.store.now() < f.until_ns else false;
    }

    pub fn pasteTo(self: *Window, to: Target) void {
        self.follow.?.until_ns = self.store.now() + typeahead.limit_ns;
        upload_paste.paste(self.alloc, c.gtk_widget_get_clipboard(self.window).?, .{ .host = to.host, .block = to.block, .ahead = to.session }, self.launches, .{ .ctx = self, .func = arrived });
    }

    pub fn typedLost(self: *Window) void {
        c.gtk_widget_error_bell(self.window);
    }

    fn termGrid(ctx: *anyopaque, w: *TerminalWidget) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.tabsHost() orelse return;
        self.settleSize(h, w);
        w.size_pending = self.sizing(h, w).pending();
    }

    fn sizing(self: *Window, h: *store_mod.Host, w: *const TerminalWidget) claim_mod.Sizing {
        return .{ .smooth = self.cfg.config.resizing.smooth, .up = h.isUp(), .stream = w.pane.stats.stream_open.load(.monotonic), .block = blockOf(h, w.pane.session, w.pane.block), .me = h.client_id, .sent = w.size_sent, .grid = w.grid, .answer = w.size_answer };
    }

    fn settleSize(self: *Window, h: *store_mod.Host, w: *TerminalWidget) void {
        const grid = w.grid;
        if (grid[0] == 0) return;
        if (unavailable(h, w.pane)) return;
        const now: Sent([4]u16) = .{ .client = h.client_id orelse return, .value = grid };
        const why: terminal_widget.Why = switch (Sent([4]u16).due(w.size_sent, now) orelse return) {
            .value => w.grid_why,
            .client => .client,
        };
        const token = self.wait(.{ .sized = w.pane.block }) orelse return;
        const sent = h.screenCall("resize", w.pane.session, w.pane.block, .{ .columns = grid[0], .rows = grid[1], .cell_width_px = grid[2], .cell_height_px = grid[3] }, .{ .reply = .{ .owner = token } }) != null;
        if (sent) {
            if (w.size_wait) |old| self.unwait(old);
            w.size_wait = token;
            w.size_answer = .owed;
            w.size_sent = now;
        } else self.unwait(token);
        const owner = ownerOf(h, w.pane.session, w.pane.block);
        const whose: enum { none, me, other } = if (owner) |o| (if (h.client_id != null and o.eql(h.client_id.?)) .me else .other) else .none;
        log.line(.{ .pane = w.pane.stats.serial }, "resize", "block={f} cols={d} rows={d} cell_w={d} cell_h={d} frame_w={d} frame_h={d} owner={t} sent={} why={t}", .{ w.pane.block, grid[0], grid[1], grid[2], grid[3], w.fb_w, w.fb_h, whose, sent, why });
    }

    /// A draw changed the grid's fit or the header's tint: the next pump
    /// settles the label and the header, as a draw is no time to change
    /// widgets or styles.
    fn termSettle(ctx: *anyopaque, _: *TerminalWidget) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.store.wake.func(self.store.wake.ctx);
    }

    fn sizeAnswered(self: *Window, owner: store_mod.Owner, b: api.BlockId, answer: claim_mod.Answer) void {
        self.unwait(owner);
        const term = (self.tabs.frames.get(b) orelse return).term orelse return;
        if (term.size_wait != owner) return;
        term.size_answer = answer;
    }

    fn settleSized(self: *Window, f: anytype, h: *store_mod.Host) void {
        const t = f.term orelse return;
        t.setSizePending(self.sizing(h, t).pending());
        f.setSized(claim_mod.sizedElsewhere(ownerOf(h, t.pane.session, t.pane.block), h.client_id, t.last_fit, t.fb_w, t.fb_h));
    }

    fn termSearch(ctx: *anyopaque, w: *TerminalWidget, downward: bool) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (self.tabs.frames.get(w.pane.block)) |fr| self.openFind(fr, downward);
    }

    fn openInsertPath(self: *Window, h: *store_mod.Host, s: api.SessionId, b: api.BlockId) void {
        const term = (self.tabs.frames.get(b) orelse return).term orelse return;
        self.dropInsertPath();
        const recent = if (self.cfg.config.insert_path.recent) if (recentKey(h)) |k| self.recents.paths(k) else &.{} else &.{};
        const owner = self.wait(.insert_path) orelse return;
        const view = InsertPathView.create(self.alloc, .{ .ctx = self, .chosen = insertChosen }, h, owner, s, b, recent) catch return self.unwait(owner);
        self.insert_path = view;
        self.popovers.openAsk(.{ .widget = term.area, .point = term.underCursor() orelse .{ 0, 0 }, .arrow = false }, view.box);
        view.begin();
        _ = c.gtk_widget_grab_focus(view.entry);
    }

    /// Recent paths are shared by every session on the host, by its key; a
    /// host whose key isn't known keeps none.
    fn recentKey(h: *const store_mod.Host) ?[]const u8 {
        return h.store.keyText(h.key orelse return null);
    }

    fn dropInsertPath(self: *Window) void {
        const view = self.insert_path orelse return;
        self.unwait(view.owner);
        view.destroy();
        self.insert_path = null;
    }

    fn insertChosen(ctx: *anyopaque, view: *InsertPathView, abs: []const u8) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.store.host(view.host) orelse return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const text = insert_path.typedText(arena.allocator(), view.start, view.home, abs) catch return;
        self.popovers.close(.ask);
        const shown = if (self.tabs.frames.get(view.block)) |f| f.term else null;
        if (shown) |term| term.typeText(text) else _ = h.blockCall("com.superlogical.terminal.write", view.session, view.block, .{ .data = text }, .{ .act = .pane });
        if (!self.cfg.config.insert_path.recent) return;
        self.recents.add(recentKey(h) orelse return, abs) catch return;
        view.recent = &.{};
    }

    fn previewFile(self: *Window, h: *store_mod.Host, s: api.SessionId, w: api.WindowId) void {
        if (self.waiting(.preview) > 0) return c.gtk_widget_error_bell(self.window);
        const Named = struct { block: api.BlockId, name: []u8 };
        const named: Named = for (self.tabs.terms()) |f| {
            const t = f.term orelse continue;
            if (!h.hasTerminalCreator(s, f.block)) continue;
            if (t.nameUnderPointer(self.tabs.overlay)) |name| break .{ .block = f.block, .name = name };
        } else return self.toasts.show(preview.nothing);
        defer self.alloc.free(named.name);
        if (!preview.serves(h.link.api_revision)) return self.toasts.show(preview.unavailable(self.arena.allocator(), preview.update_server) catch return);
        const owner = self.wait(.{ .preview = .{ .session = s, .window = w, .opener = named.block } }) orelse return;
        if (InsertPathView.listDir(h, s, named.block, named.name, "", false, owner) == null) self.unwait(owner);
    }

    fn previewAnswered(self: *Window, h: *store_mod.Host, o: store_mod.Outcome, p: Preview) void {
        defer self.unwait(o.owner);
        if (!o.ok()) return self.toasts.show(preview.refused(self.arena.allocator(), o.text()) catch return);
        switch (p.step) {
            .listing => self.previewListed(h, o, p),
            .showing => |viewer| if (self.here()) |at| if (at.s.eql(p.session) and at.w.eql(p.window)) focusBlock(self, viewer),
            .opening => if (self.cfg.config.panes.autobalance) self.owe(p.session, .{ p.window, null }, o.text()),
        }
    }

    fn previewListed(self: *Window, h: *store_mod.Host, o: store_mod.Outcome, p: Preview) void {
        const a = self.arena.allocator();
        const listing = api.parse(insert_path.Listing, a, o.text()) catch return;
        const items = [_]store_mod.Item{preview.item(listing) orelse return self.toasts.show(preview.missing(a, listing) catch return)};
        const win = (h.view(p.session) orelse return).window(p.window) orelse return;
        const step: Preview.Step = if (preview.viewer(win)) |viewer| .{ .showing = viewer } else .opening;
        const owner = self.wait(.{ .preview = .{ .session = p.session, .window = p.window, .opener = p.opener, .step = step } }) orelse return;
        const reply: store_mod.Purpose = .{ .reply = .{ .owner = owner } };
        const sent = switch (step) {
            .showing => |viewer| h.blockCall("com.superlogical.viewer.open", p.session, viewer, .{ .items = &items }, reply),
            .listing, .opening => h.openItems(p.session, p.opener, &items, reply),
        };
        if (sent == null) self.unwait(owner);
    }

    /// Opens the pane's find bar, with Find Next's and Previous's chords in
    /// its tooltips; `copy` is the direction of copy mode's search.
    fn openFind(self: *Window, fr: *@import("tab_area.zig").Frame, copy: ?bool) void {
        var bufs: [2][96]u8 = undefined;
        var tips: [2][:0]const u8 = undefined;
        for (&tips, &bufs, [_]actions.Action{ .find_next, .find_previous }) |*tip, *buf, act| {
            var chord: [48]u8 = undefined;
            const sp = actions.spec(act);
            tip.* = std.fmt.bufPrintSentinel(buf, "{s}  {s}", .{ sp.title, self.keymap.chordOf(sp.name, &chord) }, 0) catch "";
        }
        fr.find.open(tips, copy);
    }

    /// Copy mode's pill follows its cursor; it ends when another pane takes
    /// the focus.
    fn settleCopy(self: *Window, f: *@import("tab_area.zig").Frame, term: *TerminalWidget) void {
        const view = term.copyView() orelse {
            if (f.copy_words_len != 0) f.copy_pill.hide();
            f.copy_words_len = 0;
            return;
        };
        if (self.tabs.focused == null or !self.tabs.focused.?.eql(f.block)) return term.pane.send(.copy_exit);
        var place: [24]u8 = undefined;
        const words = copy_keys.pill(view, &place);
        var key: [32]u8 = undefined;
        const joined = std.fmt.bufPrint(&key, "{s} {s}", .{ words.name, words.place }) catch return;
        if (std.mem.eql(u8, joined, f.copy_words[0..f.copy_words_len])) return;
        @memcpy(f.copy_words[0..joined.len], joined);
        f.copy_words_len = @intCast(joined.len);
        f.copy_pill.set(&.{ .{ .text = words.name, .style = .name }, .{ .text = words.place } }, .bottom_right);
    }

    fn termPressed(ctx: *anyopaque, w: *TerminalWidget) void {
        focusBlock(ctx, w.pane.block);
    }

    /// A pane's focus report goes to the host whose session holds its
    /// block, the shown one or not; a pane that goes with its block, or with
    /// its host, says nothing: no program is left to tell.
    fn termFocus(ctx: *anyopaque, w: *TerminalWidget, edge: pointer.Focus) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        for (self.store.hosts.items) |h| if (h.sessionOf(w.pane.block)) |s| if (s.eql(w.pane.session)) {
            _ = h.callWith("block.event", .{ .session_id = w.pane.session, .block_id = w.pane.block, .event = .{ .type = "focus", .payload = .{ .action = @tagName(edge) } } }, .none);
            return;
        };
    }

    fn termPointer(ctx: *anyopaque, w: *TerminalWidget, pointed: terminal_widget.Pointed) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.tabsHost() orelse return;
        var mods: [keys.Mods.max_text]u8 = undefined;
        var consumed: [keys.Mods.max_text]u8 = undefined;
        _ = switch (pointed) {
            .mouse => |mouse| h.callWith("block.event", .{ .session_id = w.pane.session, .block_id = w.pane.block, .event = .{ .type = "mouse", .payload = mouse } }, .none),
            .wheel => |wheel| h.callWith("block.event", .{ .session_id = w.pane.session, .block_id = w.pane.block, .event = .{ .type = "wheel", .payload = wheel } }, .none),
            .key => |key| h.callWith("block.event", .{ .session_id = w.pane.session, .block_id = w.pane.block, .event = .{ .type = "key", .payload = keys.payload(key, &mods, &consumed) } }, .none),
            .paste_primary => {
                self.store.typedIn(h, w.pane.block);
                upload_paste.pasteText(self.alloc, c.gdk_display_get_primary_clipboard(self.display()).?, .{ .host = h.handle, .block = w.pane.block }, self.launches, .{ .ctx = self, .func = arrived });
                return;
            },
        };
    }

    fn sessionIds(self: *Window, h: *const store_mod.Host) []const api.SessionId {
        const ids = self.arena.allocator().alloc(api.SessionId, h.sessions.items.len) catch return &.{};
        for (h.sessions.items, ids) |s, *id| id.* = s.id;
        return ids;
    }

    fn settlePlace(self: *Window) void {
        for (self.store.hosts.items) |h| {
            if (!h.isUp() or !h.synced) continue;
            // The place is kept by host key: a host without one isn't shown.
            const k = h.key orelse {
                h.leave();
                continue;
            };
            if (self.follow) |f| if (f.block != null and !f.left and h.joined == null and std.meta.eql(f.session, h.attached)) continue;
            if (close.takeExited(h, if (self.place.shownHost(k)) self.place.session else null)) |s| self.endSession(h, s, .none);
            if (self.place.shownHost(k)) {
                if (self.place.session) |s| if (h.session(s) == null) {
                    self.place.sessionGone(s, self.place.lastShown(k, self.sessionIds(h)));
                };
                if (self.place.session == null) if (h.sessions.items.len > 0) {
                    _ = self.place.show(k, h.sessions.items[0].id, false) catch {};
                };
            } else if (self.place.takes(k)) {
                const s = self.place.pick(k, self.sessionIds(h)) orelse continue;
                _ = self.place.show(k, s, false) catch {};
            }
            if (self.place.shownHost(k)) if (self.place.session) |s| {
                if (h.attached == null or !h.attached.?.eql(s)) h.attach(s);
                if (h.view(s)) |v| self.place.keepTab(v);
            };
            if (!self.place.shownHost(k)) h.leave();
        }
    }

    /// The session a host's first bootstrap attaches, asked as it is added.
    fn wantFor(ctx: *anyopaque, host: store_mod.HostKey) ?api.SessionId {
        const self: *Window = @ptrCast(@alignCast(ctx));
        return self.place.wanted(host);
    }

    pub fn shownHost(self: *const Window) ?*store_mod.Host {
        return self.store.hostByKey(self.place.host orelse return null);
    }

    fn tabsHost(self: *const Window) ?*store_mod.Host {
        return self.store.host(self.tabs.host orelse return null);
    }

    fn savedHost(self: *const Window) ?*store_mod.Host {
        return self.store.hostByKey(self.place.saved_host orelse return null);
    }

    fn refreshContent(self: *Window) void {
        const h = self.place.pageHost(self.store) orelse return;
        if (h.conn != .up) return self.showTrouble(h);
        if (self.place.session != null) return self.showTabs(h);
        const text = if (self.shownHost() != null and h.synced) "No sessions" else if (self.savedHost()) |held| if (hosts.connecting(self.arena.allocator(), held)) |page| page.title else |_| "Connecting" else if (self.place.saved_host != null or !h.synced) "Connecting" else "No sessions";
        self.setStatus("nom", text, .none, .none);
        c.gtk_stack_set_visible_child_name(@ptrCast(self.stack), "status");
    }

    /// A host that isn't up: its panes, if on screen, keep their screens
    /// under the pill; otherwise the status page says why, as the row's
    /// popover does, with Retry, or offers to start the local server.
    fn showTrouble(self: *Window, h: *store_mod.Host) void {
        if (!self.showsPlace(h)) c.gtk_stack_set_visible_child_name(@ptrCast(self.stack), "status");
        const a = self.arena.allocator();
        const t = (hosts.trouble(a, h, addressOf(h), self.start.state) catch null) orelse {
            const page = hosts.connecting(a, h) catch return;
            return self.setStatus(page.title, null, .none, if (page.spins) .spinner else .none);
        };
        var text: std.Io.Writer.Allocating = .init(a);
        text.writer.writeAll(t.body) catch {};
        if (t.detail.len > 0) text.writer.print("\n\n{s}", .{t.detail}) catch {};
        if (t.since_wall_ms) |ms| text.writer.print("\n\n{s}", .{sinceLine(a, ms)}) catch {};
        const icon: PageIcon = if (t.trying) .spinner else if (t.page_icon.len > 0) .{ .named = t.page_icon } else .none;
        if (t.details.len > 0) c.gtk_button_set_label(@ptrCast(self.status_details), t.details.ptr);
        self.setStatus(a.dupeSentinel(u8, t.page_title, 0) catch "", a.dupeSentinel(u8, text.written(), 0) catch "", if (t.start) .start else if (t.details.len > 0) .details else if (t.retry) .retry else .none, icon);
    }

    const PageIcon = union(enum) { none, named: [:0]const u8, spinner };

    /// Written only where it differs, so a refresh that changes nothing
    /// leaves the page's layout alone.
    fn setStatus(self: *Window, title: [:0]const u8, description: ?[:0]const u8, button: enum { none, retry, details, start }, icon: PageIcon) void {
        const page: *c.AdwStatusPage = @ptrCast(self.status);
        const name: ?[*:0]const u8 = if (icon == .named) icon.named.ptr else null;
        if (c.g_strcmp0(c.adw_status_page_get_icon_name(page), name) != 0) c.adw_status_page_set_icon_name(page, name);
        const spins = c.adw_status_page_get_paintable(page) != null;
        if (spins != (icon == .spinner)) {
            const spinner: ?*c.GdkPaintable = if (icon == .spinner) @ptrCast(c.adw_spinner_paintable_new(self.status)) else null;
            defer if (spinner) |held| g.unref(held);
            c.adw_status_page_set_paintable(page, spinner);
        }
        const markup = g.escapedRaw(title);
        defer g.freeEscaped(markup);
        if (c.g_strcmp0(c.adw_status_page_get_title(page), markup) != 0) c.adw_status_page_set_title(page, markup);
        const escaped: ?[*:0]u8 = if (description) |text| g.escapedRaw(text) else null;
        defer if (escaped) |text| g.freeEscaped(text);
        if (c.g_strcmp0(c.adw_status_page_get_description(page), escaped) != 0) c.adw_status_page_set_description(page, escaped);
        g.setVisible(self.status_retry, button == .retry);
        g.setVisible(self.status_details, button == .details);
        g.setVisible(self.status_start, button == .start);
    }

    fn showsPlace(self: *Window, h: *store_mod.Host) bool {
        if (self.tabs.host != h.handle) return false;
        const s = self.place.session orelse return false;
        const v = h.view(s) orelse return false;
        const w = v.window(self.place.tab(v) orelse return false) orelse return false;
        return self.tabs.frames.contains(w.focused_block_id orelse return false);
    }

    fn audioSaid(ctx: *anyopaque, key: desk_toasts.Key, toast: ?desk_toasts.Toast) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (toast) |said| self.toasts.show(said) else self.toasts.dismiss(key);
    }

    pub fn sleeping(ctx: *anyopaque) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.audio.lines.sleeping();
    }

    pub fn woke(ctx: *anyopaque, resumed: bool) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        log.line(.main, "wake", "resumed={}", .{resumed});
        self.store.woke();
        for (self.tabs.terms()) |f| if (f.term) |t| t.pane.send(.{ .retry = .woke });
        self.audio.lines.woke(resumed);
        if (self.update.failed) self.checkUpdate();
        self.scheduleUpdate();
        self.refresh();
    }

    fn statusRetry(self: *Window) void {
        const h = self.place.pageHost(self.store) orelse return;
        self.store.retry(h);
    }

    fn statusDetails(self: *Window) void {
        self.showWait(self.place.pageHost(self.store) orelse return);
    }

    fn keyboardHeld(ctx: *anyopaque) bool {
        const self: *Window = @ptrCast(@alignCast(ctx));
        return self.popovers.takesKeys() or (self.palette.open and self.keyboardIn(self.palette.root));
    }

    fn windowPressed(_: *c.GtkGestureClick, _: c.gint, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        self.awaited = null;
        if (!self.palette.open) return;
        const at = c.gtk_widget_pick(self.window, x, y, c.GTK_PICK_DEFAULT) orelse return;
        if (within(at, self.toasts.box) or within(at, self.palette.root)) return;
        if (!self.palette.opts.sticky) return self.palette.close();
        for (self.tabs.frames.values()) |f| if (within(at, f.root)) {
            if (self.palette.asking != .prompt) return self.palette.close();
            if (f.term) |t| t.grabFocus();
        };
    }

    fn leavePrompt(self: *Window) void {
        if (!self.palette.open or self.palette.asking != .prompt) return;
        c.gtk_window_set_focus(@ptrCast(self.window), null);
        self.tabs.grab();
    }

    fn within(widget: *c.GtkWidget, box: *c.GtkWidget) bool {
        return widget == box or c.gtk_widget_is_ancestor(widget, box) != 0;
    }

    fn keyboardIn(self: *Window, box: *c.GtkWidget) bool {
        const focus = c.gtk_window_get_focus(@ptrCast(self.window)) orelse return false;
        return c.gtk_widget_is_ancestor(focus, box) != 0;
    }

    fn popoverClosed(ctx: *anyopaque, before: ?*c.GtkWidget) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.keyboardBack(before);
    }

    fn dialogChanged(self: *Window) void {
        if (c.adw_application_window_get_visible_dialog(@ptrCast(self.window)) == null) self.keyboardBack(c.gtk_window_get_focus(@ptrCast(self.window)));
    }

    fn keyboardBack(self: *Window, before: ?*c.GtkWidget) void {
        if (before) |held| if (self.keepsKeyboard(held) and c.gtk_widget_grab_focus(held) != 0) return;
        self.tabs.grab();
    }

    fn keepsKeyboard(self: *Window, widget: *c.GtkWidget) bool {
        if (c.gtk_widget_get_mapped(widget) == 0) return false;
        for (self.tabs.frames.values()) |f| if (c.gtk_widget_is_ancestor(widget, f.root) != 0) return f.focused;
        return true;
    }

    fn boxOpen(self: *Window) bool {
        return !self.chordsReach() or c.adw_application_window_get_visible_dialog(@ptrCast(self.window)) != null;
    }

    fn settleBoxes(self: *Window) void {
        if (self.palette.open) if (self.paletteAbout()) |subject| if (!self.store.stands(subject)) self.palette.close();
        if (c.gtk_widget_get_visible(self.popovers.menu) != 0) if (self.menu_target) |t| {
            if (!self.store.stands(.{ .host = t.host, .session = t.session, .window = t.window, .block = t.block })) self.popovers.close(.menu);
        };
        if (self.popovers.asked()) |box| if (self.askedAbout(box)) |subject| if (!self.store.stands(subject)) self.popovers.close(.ask);
    }

    fn paletteAbout(self: *const Window) ?store_mod.About {
        return switch (self.palette.asking) {
            inline .rename_session, .forward_port => |t| .{ .host = t.host, .session = t.session },
            .rename_tab => |t| .{ .host = t.host, .session = t.session, .window = t.window },
            .rename_pane, .move_to_tab => |t| .{ .host = t.host, .session = t.session, .block = t.block },
            .directory => if (self.folder) |d| .{ .host = d.host, .session = d.session, .block = d.block } else null,
            else => null,
        };
    }

    fn askedAbout(self: *const Window, box: *c.GtkWidget) ?store_mod.About {
        if (c.gtk_widget_has_css_class(box, "nom-question") != 0) {
            const t = self.asked_close orelse return null;
            return .{ .host = t.host, .session = t.session, .window = t.window, .block = t.block };
        }
        const path = self.insert_path orelse return null;
        return if (path.box == box) .{ .host = path.host, .session = path.session, .block = path.block } else null;
    }

    fn showsWait(self: *const Window, h: *const store_mod.Host) bool {
        return switch (self.palette.asking) {
            .host_login => |handle| handle == h.handle,
            .host_question => |asked| asked.host == h.handle,
            else => false,
        };
    }

    fn signsIn(self: *const Window, h: *const store_mod.Host) bool {
        return self.palette.asking == .host_question and self.showsWait(h);
    }

    fn noticeBack(self: *Window, h: *const store_mod.Host) void {
        self.toasts.show(hosts.waitNotice(h) orelse return);
    }

    fn showWait(self: *Window, h: *store_mod.Host) void {
        const q = if (h.question) |*held| held else return self.showLogin(h);
        if (hosts.stale(q, self.store.asleepNow())) return self.askAnew(h);
        self.openSignIn(h, q.serial, self.signInOpts(h, q, .asking) catch return);
        self.toasts.dismiss(.{ .host_waiting = h.handle });
    }

    fn signInOpts(self: *Window, h: *const store_mod.Host, q: *const store_mod.Question, part: hosts.BoxPart) !palette.Opts {
        const box = try hosts.answerBox(self.arena.allocator(), h, q, part);
        return .{ .placeholder = box.placeholder, .note = box.note, .sticky = true, .cancels = true, .signing_in = part == .signing_in, .box = .secret, .pick_only = q.asks == .host_key };
    }

    fn openSignIn(self: *Window, h: *const store_mod.Host, serial: ?u32, opts: palette.Opts) void {
        const asking: Asking = .{ .host_question = .{ .host = h.handle, .serial = serial } };
        if (!opts.pick_only) return self.palette.openText(asking, h.name, opts);
        self.palette.openList(asking, h.name, &hosts.host_key_rows, &.{}, opts);
        self.palette.pick(null);
    }

    fn askAnew(self: *Window, h: *store_mod.Host) void {
        if (self.palette.open) self.palette.close();
        self.store.askAgain(h);
        self.awaited = h.handle;
    }

    fn settleAwaited(self: *Window) void {
        const h = self.store.host(self.awaited orelse return) orelse return;
        const next = hosts.awaited(h, self.boxOpen());
        if (next == .keep) return;
        self.awaited = null;
        if (next == .open) self.showWait(h);
    }

    fn answerQuestion(self: *Window, asked: palette.HostQuestion, text: []const u8) void {
        const h = self.store.host(asked.host) orelse return;
        const opts = self.signInOpts(h, if (h.question) |*q| q else return, .signing_in) catch return;
        self.added.add(self.alloc, h.listed_id) catch {};
        self.store.answer(h, asked.serial orelse return, text);
        self.openSignIn(h, null, opts);
        self.settleWaits();
        self.refresh();
    }

    fn cancelLogin(self: *Window, handle: store_mod.HostHandle) void {
        const h = self.store.host(handle) orelse return;
        self.added.remove(self.alloc, h.listed_id);
        self.store.cancelLogin(h);
        self.settleWaits();
        self.refresh();
    }

    fn settleSignIn(self: *Window, h: *store_mod.Host) void {
        if (!self.signsIn(h)) return;
        switch (hosts.boxNext(h, self.palette.asking.host_question.serial)) {
            .keep => {},
            .ask, .login => self.showWait(h),
            .close => self.palette.close(),
            .lapse => {
                self.added.add(self.alloc, h.listed_id) catch {};
                self.palette.close();
            },
        }
    }

    fn showLogin(self: *Window, h: *store_mod.Host) void {
        const login = h.login orelse return;
        const items = links.loginItems(self.arena.allocator(), login.text) catch return;
        const pick: ?usize = if (self.signsIn(h)) null else if (self.showsWait(h)) links.samePick(self.palette.items, self.palette.selected(), items) else 0;
        self.palette.openList(.{ .host_login = h.handle }, h.name, items, &.{}, .{ .placeholder = hosts.login_title, .note = login.text, .pick_only = true });
        self.palette.pick(pick);
        self.toasts.dismiss(.{ .host_waiting = h.handle });
    }

    fn settleWaits(self: *Window) void {
        for (self.store.waits_changed.items) |h| {
            const key: desk_toasts.Key = .{ .host_waiting = h.handle };
            if (hosts.waitNotice(h)) |held| {
                if (self.toasts.rowOf(key) != null) self.toasts.show(held);
            } else self.toasts.dismiss(key);
            if (self.showsWait(h) and !self.signsIn(h)) if (h.question != null or h.login != null) self.showWait(h) else self.palette.close();
        }
        self.settleAwaited();
        const now = self.store.now();
        for (self.store.hosts.items) |h| {
            const due = hosts.noticeDue(h, now);
            self.settleSignIn(h);
            if (!due) continue;
            if (!self.showsWait(h)) self.noticeBack(h);
            self.store.changed();
        }
        g.stopSource(&self.login_timer);
        const at = hosts.nextLoginDue(self.store) orelse return;
        self.login_timer = c.g_timeout_add(@intCast((at - now) / std.time.ns_per_ms + 1), &loginTimer, self);
    }

    fn loginTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.login_timer = 0;
        self.pump();
        return 0;
    }

    fn settleAudio(self: *Window) void {
        g.stopSource(&self.audio_timer);
        const ms = self.audio.lines.waitMs() orelse return;
        self.audio_timer = c.g_timeout_add(ms, &audioTimer, self);
    }

    fn audioTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.audio_timer = 0;
        self.pump();
        return 0;
    }

    fn settleServer(self: *Window) void {
        const own = self.store.ownHost() orelse return;
        if (self.start.state == .failed and own.isUp()) self.start.state = .idle;
        if (self.start.state == .waiting) switch (hosts.stage(own)) {
            .up, .failed => self.start.state = .idle,
            .connecting, .reconnecting, .paused => {},
        };
        if (self.restarting and own.conn == .down) {
            self.restarting = false;
            self.startServer();
        }
        if (own.isUp() and own.instance.exit_empty and !own.instance.warned) {
            own.instance.warned = true;
            self.toasts.show(server_words.exitsEmpty());
        }
    }

    /// What a dialog opens over: the Settings window when the person is in
    /// it, else the main window.
    pub fn dialogParent(self: *Window) *c.GtkWidget {
        if (self.settings) |s| if (c.gtk_window_is_active(@ptrCast(s.window)) != 0) return s.window;
        return self.window;
    }

    pub fn askServer(self: *Window, over: *c.GtkWidget, restart: bool) void {
        const own = self.store.ownHost() orelse return;
        if (!own.isUp()) return;
        self.asking_server = if (restart) .restart else .stop;
        popover.confirmDialog(over, .{
            .title = if (restart) server_words.restart_heading else server_words.stop_heading,
            .body = server_words.confirm_body,
            .confirm = if (restart) server_words.restart_confirm else server_words.stop_confirm,
            .confirm_id = "go",
        }, &serverAnswered, self);
    }

    fn serverAnswered(_: *c.AdwAlertDialog, response: [*:0]const u8, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        if (!std.mem.eql(u8, std.mem.span(response), "go")) return;
        const own = self.store.ownHost() orelse return;
        if (own.callWith("server.stop", api.NoArgs{}, .{ .act = .server_stop }) == null) return;
        self.restarting = self.asking_server == .restart;
    }

    /// The version the rex on PATH prints, asked once, for the Server page's
    /// "After Restart" and its notice.
    pub fn askInstalled(self: *Window) void {
        if (self.installed_cancel != null) return;
        const cancel = c.g_cancellable_new();
        self.installed_cancel = cancel;
        _ = proc.run(self.version_argv.ptr, cancel, &installedRead, self);
    }

    pub fn scheduleUpdate(self: *Window) void {
        g.stopSource(&self.update_timer);
        const due_in = self.update.dueIn(self.wall()) orelse return;
        if (due_in == 0) return self.checkUpdate();
        self.update_timer = c.g_timeout_add(@intCast(@min(due_in, std.math.maxInt(u31))), &updateDue, self);
    }

    pub fn checkUpdate(self: *Window) void {
        if (!self.update.canCheck()) return;
        if (!g.inThread([]const u8, update_mod.Answer, self.update.feed, self.update_fetch, dropAnswer, self.launches, updateAnswered, self)) return;
        self.update.asked();
        if (self.settings) |open| open.follow();
    }

    fn fetchLatest(feed: []const u8) update_mod.Answer {
        return .{ .location = release.redirect(std.heap.c_allocator, feed, release.page_ms), .replaceable = install.replaceable(.{}) };
    }

    fn dropAnswer(answer: update_mod.Answer) void {
        std.heap.c_allocator.free(answer.location catch return);
    }

    fn updateAnswered(ctx: ?*anyopaque, answer: update_mod.Answer) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        defer dropAnswer(answer);
        if (self.update.answered(self.wall(), answer)) |tag| {
            self.update.announce(tag);
            self.toastUpdate();
        }
        self.scheduleUpdate();
        if (self.settings) |open| open.follow();
    }

    fn updateDue(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.update_timer = 0;
        self.scheduleUpdate();
        return 0;
    }

    pub fn updateButton(self: *Window, id: u32) void {
        switch (id) {
            update_mod.view_release => self.openLink(self.update.release orelse return),
            update_mod.check_now => self.checkUpdate(),
            update_mod.install => self.startUpdate(),
            update_mod.cancel => if (self.update_job) |job| job.cancel(),
            update_mod.relaunch => {
                self.relaunching = self.alloc.dupeSentinel(u8, self.update_job.?.file.?, 0) catch return;
                self.closeSoon();
            },
            else => {},
        }
    }

    fn startUpdate(self: *Window) void {
        if (self.update_job != null or self.update.offer() == null) return;
        if (install.Install.create(self.alloc, self.update_from, &self.update, self.store.wake)) |job| {
            self.update_job = job;
            self.update.step = .downloading;
        } else |err| self.update.ended(.{ .failed = err });
        self.showUpdate();
    }

    fn serveUpdate(self: *Window) void {
        if (self.update.step != .downloading) return;
        self.update.ended((self.update_job orelse return).outcome() orelse return);
        if (self.update.step != .ready) self.dropUpdate();
        self.showUpdate();
    }

    fn dropUpdate(self: *Window) void {
        if (self.update_job) |job| job.destroy();
        self.update_job = null;
    }

    fn showUpdate(self: *Window) void {
        if (self.update.step == .none) self.toasts.dismiss(.update) else self.toastUpdate();
        if (self.settings) |open| open.follow();
    }

    fn toastUpdate(self: *Window) void {
        var buf: [64]u8 = undefined;
        self.toasts.show(self.update.toast(&buf));
    }

    /// A window that went meanwhile cancelled the read, and is answered no more.
    fn installedRead(ctx: ?*anyopaque, result: proc.Result) void {
        if (!result.read) return;
        const self: *Window = @ptrCast(@alignCast(ctx));
        const text = server_words.installedOf(result.out) orelse return;
        self.installed = self.alloc.dupe(u8, text) catch return;
        if (self.settings) |open| open.follow();
    }

    /// A host dropped before another on Settings › Remote Hosts (before is
    /// null for the end): the order the sidebar follows. The page and the
    /// sidebar redraw on the next pass, never inside the drop that asked.
    pub fn moveHost(self: *Window, id: []const u8, before: ?[]const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const list = hosts.pageRows(a, self.store) catch return;
        const ids = a.alloc([]const u8, list.len) catch return;
        for (list, ids) |r, *out| out.* = r.id;
        const order = hosts.moved(a, ids, id, before) catch return;
        self.store.setHostOrder(order) catch return;
    }

    pub const HostPress = enum { button, info };

    /// A press on a host's row in Settings › Remote Hosts: its Retry or
    /// Connect, or its (i).
    pub fn pressHost(self: *Window, id: []const u8, which: HostPress) void {
        if (which == .info) return self.run(.{ .action = .host_edit, .host = id });
        const h = hosts.named(self.store, id) orelse return;
        if (h.conn == .paused) return self.run(.{ .action = .host_connect, .host = id });
        self.store.retry(h);
    }

    /// Runs Start Rex Server's command as the window's child, only on the
    /// person's press; its end asks the link to dial again.
    fn startServer(self: *Window) void {
        if (self.start.state == .running) return;
        const own = self.store.ownHost() orelse return;
        var built: [7]?[*:0]const u8 = undefined;
        const argv = self.start_argv orelse argv: {
            const path = switch (own.dialTry()) {
                .unix => |p| p,
                .tcp, .ssh => return self.startFailed("this computer's server isn't on a Unix socket"),
            };
            built = hosts.startArgv(std.fmt.bufPrintSentinel(&self.start.socket, "unix://{s}", .{path}, 0) catch return self.startFailed("its socket path is too long"));
            break :argv &built;
        };
        var pid: c.GPid = 0;
        var err_fd: c_int = -1;
        var err: ?*c.GError = null;
        if (c.g_spawn_async_with_pipes(null, @ptrCast(@constCast(argv.ptr)), null, c.G_SPAWN_SEARCH_PATH | c.G_SPAWN_DO_NOT_REAP_CHILD | c.G_SPAWN_STDOUT_TO_DEV_NULL, null, null, &pid, null, null, &err_fd, &err) == 0) {
            defer if (err) |e| c.g_error_free(e);
            return self.startFailed(if (err) |e| std.mem.span(e.*.message) else "it didn't start");
        }
        _ = c.g_unix_set_fd_nonblocking(err_fd, 1, null);
        self.start.state = .running;
        self.start.err_fd = err_fd;
        self.start.watch = c.g_child_watch_add(pid, &startExited, self);
        self.refresh();
    }

    fn startFailed(self: *Window, why: []const u8) void {
        self.start.say(why);
        self.start.state = .{ .failed = self.start.saidText() };
        self.refresh();
    }

    fn startExited(pid: c.GPid, wait_status: c.gint, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        self.start.watch = 0;
        c.g_spawn_close_pid(pid);
        var buf: [512]u8 = undefined;
        const n = os.read(self.start.err_fd, &buf) catch 0;
        os.close(self.start.err_fd);
        self.start.err_fd = -1;
        var err: ?*c.GError = null;
        if (c.g_spawn_check_wait_status(wait_status, &err) != 0) {
            self.start.state = .waiting;
            if (self.store.ownHost()) |h| self.store.retry(h);
        } else {
            defer c.g_error_free(err);
            const line = std.mem.sliceTo(buf[0..n], '\n');
            var said: [Start.max]u8 = undefined;
            return self.startFailed(std.fmt.bufPrint(&said, "{s}{s}{s}", .{ std.mem.span(err.?.*.message), if (line.len > 0) ": " else "", line }) catch line);
        }
        self.refresh();
    }

    fn rowPill(self: *Window, key: rows.Key) void {
        const row = rows.find(self.listed, key) orelse return;
        const h = self.store.host(row.target.host) orelse return;
        if (h.question != null) self.showWait(h) else self.store.retry(h);
    }

    fn rowLead(self: *Window, key: rows.Key, anchor: *c.GtkWidget) bool {
        const row = rows.find(self.listed, key) orelse return false;
        if (!row.trouble) return false;
        const a = self.arena.allocator();
        var host: ?store_mod.HostHandle = null;
        const t: hosts.Trouble = switch (row.target) {
            .host => |handle| found: {
                const h = self.store.host(handle) orelse return false;
                if (h.waits()) {
                    self.showWait(h);
                    return true;
                }
                host = handle;
                break :found (hosts.trouble(a, h, addressOf(h), self.start.state) catch return false) orelse return false;
            },
            else => found: {
                for (self.store.refused.items) |r| if (std.meta.eql(rows.refusedKey(r.listed_id), key)) break :found hosts.refusal(a, r) catch return false;
                return false;
            },
        };
        self.trouble_host = host;
        self.popovers.openAsk(.{ .widget = anchor, .side = if (self.above()) c.GTK_POS_BOTTOM else c.GTK_POS_RIGHT, .from_start = self.above() }, self.troubleBox(a, t) catch return false);
        return true;
    }

    fn troubleBox(self: *Window, a: std.mem.Allocator, t: hosts.Trouble) !*c.GtkWidget {
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 8).?;
        c.gtk_widget_add_css_class(box, "nom-trouble");
        const head = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        c.gtk_box_append(@ptrCast(head), if (t.trying) c.adw_spinner_new().? else c.gtk_image_new_from_icon_name("dialog-warning-symbolic").?);
        const title = c.gtk_label_new((try a.dupeSentinel(u8, t.title, 0)).ptr).?;
        c.gtk_widget_add_css_class(title, "heading");
        c.gtk_box_append(@ptrCast(head), title);
        c.gtk_box_append(@ptrCast(box), head);
        var lines: [3][]const u8 = .{ t.body, t.detail, if (t.since_wall_ms) |ms| sinceLine(a, ms) else "" };
        for (&lines, 0..) |text, i| {
            if (text.len == 0) continue;
            const label = c.gtk_label_new((try a.dupeSentinel(u8, text, 0)).ptr).?;
            c.gtk_label_set_wrap(@ptrCast(label), 1);
            c.gtk_label_set_max_width_chars(@ptrCast(label), 36);
            c.gtk_label_set_xalign(@ptrCast(label), 0);
            if (i == lines.len - 1) c.gtk_widget_add_css_class(label, "dim-label");
            c.gtk_box_append(@ptrCast(box), label);
        }
        if (t.retry) {
            const retry = c.gtk_button_new().?;
            const inner = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
            c.gtk_box_append(@ptrCast(inner), c.gtk_image_new_from_icon_name("view-refresh-symbolic").?);
            c.gtk_box_append(@ptrCast(inner), c.gtk_label_new("Retry").?);
            c.gtk_button_set_child(@ptrCast(retry), inner);
            c.gtk_widget_add_css_class(retry, "nom-trouble-retry");
            g.connect(retry, "clicked", g.bind(Window, Window.troubleRetry), self);
            c.gtk_box_append(@ptrCast(box), retry);
        }
        if (t.start) {
            const start = c.gtk_button_new_with_label(hosts.start_label).?;
            c.gtk_widget_add_css_class(start, "suggested-action");
            g.connect(start, "clicked", g.bind(Window, Window.troubleStart), self);
            c.gtk_box_append(@ptrCast(box), start);
        }
        return box;
    }

    fn troubleStart(self: *Window) void {
        self.popovers.close(.ask);
        self.startServer();
    }

    fn troubleRetry(self: *Window) void {
        self.popovers.close(.ask);
        const held = self.trouble_host orelse return;
        self.trouble_host = null;
        const h = self.store.host(held) orelse return;
        self.store.retry(h);
    }

    fn showTabs(self: *Window, h: *store_mod.Host) void {
        c.gtk_stack_set_visible_child_name(@ptrCast(self.stack), "tabs");
        const none = self.showsNoTabs(h);
        c.gtk_widget_set_visible(self.empty, @intFromBool(none));
        c.gtk_widget_set_visible(self.tabs.overlay, @intFromBool(!none));
    }

    fn showsNoTabs(self: *const Window, h: *const store_mod.Host) bool {
        const v = h.view(self.place.session orelse return false) orelse return false;
        return h.isUp() and self.place.tabless(v) and !self.leaving(v);
    }

    fn newTabClicked(self: *Window) void {
        self.run(.{ .action = .tab_new });
    }

    fn sidebarSignal(ctx: *anyopaque, event: sidebar_mod.Event) bool {
        const self: *Window = @ptrCast(@alignCast(ctx));
        switch (event) {
            .activate => |key| self.rowClicked(key),
            .mode => |activity| self.sidebarMode(activity),
            .filter => |filter| self.filterEvent(filter),
            .menu => |m| self.rowMenu(m.key, m.at),
            .close => |key| self.rowClose(key),
            .fold => |key| self.rowFold(key),
            .add => |key| self.rowAdd(key),
            .hover => |h| self.rowHovered(h.key, h.inside),
            .lead => |lead| return self.rowLead(lead.key, lead.anchor),
            .pill => |key| self.rowPill(key),
            .act => |action| self.run(.{ .action = action }),
            .hosts => |anchor_widget| self.rowHosts(anchor_widget),
            .width => |width| self.choices.set(.width, prefs.clampWidth(width)),
            .drag => |key| return rows.draggable(self.listed, key),
            .drop => |d| return self.rowDropped(d.dragged, d.over, d.below, d.commit),
            .rested => self.rowsRested(),
            .let_go => self.titleTick(),
        }
        return false;
    }

    fn rowClicked(self: *Window, key: rows.Key) void {
        const row = rows.find(self.listed, key) orelse return;
        if (row.fold != .none) return self.rowFold(key);
        self.go(row.target, true);
        self.leavePrompt();
    }

    fn togglePaused(self: *Window) void {
        self.paused_open = !self.paused_open;
        self.refresh();
    }

    /// Acts on a sidebar row's target. The target is a copy: what it acts on
    /// may rebuild the list it came from.
    fn go(self: *Window, target: rows.Target, picked: bool) void {
        if (picked) self.endFollow();
        self.history.moved();
        self.syncHistory();
        switch (target) {
            .none, .host => {},
            .block => |t| return self.detachedClicked(self.store.host(t.host) orelse return, t.session, t.block),
            .session => |t| {
                const h = self.store.host(t.host) orelse return;
                ask(h, self.showSessionBy(h, t.session, picked));
            },
            .tab => |t| {
                const h = self.store.host(t.host) orelse return;
                if (!self.place.isShown(h.key, t.session)) ask(h, self.showSessionBy(h, t.session, picked));
                ask(h, self.showTabBy(h, t.session, t.window, picked));
                if (t.block) |b| _ = h.callWith("session.focus_block", .{ .session_id = t.session, .block_id = b }, .none);
            },
        }
        self.refresh();
    }

    /// Go to Tab `n`: the nth tab row of the whole sidebar, on any host and
    /// session, the one its digit is on.
    fn goToNumber(self: *Window, n: u32, picked: bool) void {
        const row = (rows.goTo(self.arena.allocator(), self.listed, self.rowsInput(), n) catch return) orelse return;
        self.go(row.target, picked);
    }

    pub fn showSession(self: *Window, h: *store_mod.Host, s: api.SessionId) void {
        ask(h, self.showSessionBy(h, s, true));
    }

    /// A session shown by the person's pick is saved; one an agent shows (Go
    /// to Session) isn't. The tab to assert is the caller's to send.
    fn showSessionBy(self: *Window, h: *store_mod.Host, s: api.SessionId, picked: bool) place_mod.Ask {
        self.claim.pick(s, if (picked) h.link.up_gen else null);
        const ask_for = self.place.show(h.key orelse return .none, s, picked) catch return .none;
        if (h.attached == null or !h.attached.?.eql(s)) h.attach(s);
        return ask_for;
    }

    fn showTabBy(self: *Window, h: *store_mod.Host, s: api.SessionId, w: api.WindowId, picked: bool) place_mod.Ask {
        self.claim.pick(s, if (picked) h.link.up_gen else null);
        return self.place.showTab(s, w, picked) catch .none;
    }

    /// Go to Session: the named session, on whichever host holds it, and its
    /// named tab, else its remembered one; with none named, Change Session.
    fn select(self: *Window, r: prompts.Run) void {
        const s = api.SessionId.parse(r.session_id orelse return self.askSessions()) catch return;
        const h = self.holder(s) orelse return;
        if (!self.place.isShown(h.key, s)) ask(h, self.showSessionBy(h, s, !r.remote));
        if (r.window_id) |text| if (api.WindowId.parse(text)) |w| ask(h, self.showTabBy(h, s, w, !r.remote)) else |_| {};
        self.refresh();
    }

    fn holder(self: *const Window, s: api.SessionId) ?*store_mod.Host {
        for (self.store.hosts.items) |h| if (h.isUp() and h.session(s) != null) return h;
        return null;
    }

    fn anchorOf(w: *const api.Window) ?api.BlockId {
        return w.focused_block_id orelse for (w.layerList()) |l| {
            if (l.blockList().len > 0) break l.blockList()[0].block_id;
        } else null;
    }

    fn ask(h: *store_mod.Host, a: place_mod.Ask) void {
        switch (a) {
            .none => {},
            .focus_window => |f| _ = h.callWith("session.focus_window", .{ .session_id = f.session, .window_id = f.window }, .none),
        }
    }

    fn here(self: *Window) ?Here {
        const at = self.hereOn(null) orelse return null;
        return if (at.h.isUp()) at else null;
    }

    /// The tab a run acts on: the menu's, else the shown one, its host up
    /// or not, as a down keeps the host's sessions and views until the next
    /// bootstrap (Host.drop).
    fn hereOn(self: *Window, on: ?prompts.On) ?Here {
        const h = (if (on) |t| t.host else self.shownHost()) orelse return null;
        const s = if (on) |t| t.session else self.place.session orelse return null;
        const v = h.view(s) orelse return null;
        if (on == null and self.leaving(v)) return null;
        const w = (if (on) |t| t.window else null) orelse self.place.tab(v) orelse return null;
        const win = v.window(w) orelse return null;
        return .{ .h = h, .s = s, .v = v, .w = w, .win = win };
    }

    /// A press goes where desk/press.zig decides: a binding runs, once
    /// unless its action repeats, a sequence waits for its next key, a mode
    /// swallows or leaves, or the key goes on to the focused terminal, with
    /// a sequence's earlier keys when it ends one. A repeat of a press the
    /// window took never reaches the program.
    fn windowKey(ctrl: *c.GtkEventControllerKey, keyval: c.guint, keycode: c.guint, state: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        const old = watch.main.mark.label(.input, 0);
        defer watch.main.mark.back(old);
        self.awaited = null;
        self.forwarded = null;
        if (self.swallowed) |key| if (key == keycode) return 1;
        if (keyval == c.GDK_KEY_Escape and self.tabs.cancelCarry()) {
            self.swallowed = keycode;
            return 1;
        }
        self.dismissCard();
        var buf: [8]u8 = undefined;
        const p = modifiers.pressOf(ctrl, keyval, keycode, state, &buf);
        if (self.palette.open and self.palette.opts.signing_in) {
            self.swallowed = keycode;
            if (self.togglesPalette(p)) self.palette.close() else _ = palette.Palette.onKey(ctrl, keyval, keycode, state, &self.palette);
            return 1;
        }
        const held = keycode < self.consumed.capacity() and self.consumed.isSet(keycode);
        const typed_in = self.paneWithKeys();
        if (keycode < self.passed.capacity() and self.passed.isSet(keycode)) {
            const picks_again = (self.palette.open or self.keyboardIn(self.toasts.box)) and (keyval == c.GDK_KEY_Return or keyval == c.GDK_KEY_KP_Enter);
            if (std.meta.eql(self.passed_to, typed_in) and !picks_again) {
                if (self.lua_key == keycode) self.forwarded = .{ .lua = true, .prefix = &.{} };
                return 0;
            }
            self.swallowed = keycode;
            return 1;
        }
        if (!self.chordsReach()) {
            // The recorder takes every key, bound or not.
            if (self.palette.open and self.palette.opts.record) {
                self.swallowed = keycode;
                return 0;
            }
            // The palette, or a popover, has the keys: only the palette's
            // own toggle closes it.
            if (held) return 1;
            if (!self.palette.open or !self.togglesPalette(p)) {
                self.passOn(keycode, typed_in);
                return 0;
            }
            self.palette.close();
            if (keycode < self.consumed.capacity()) self.consumed.set(keycode);
            return 1;
        }
        if (self.typingInField(p)) {
            self.passOn(keycode, typed_in);
            return 0;
        }
        const outcome = press.decide(&self.presses, &self.keymap, p, held, self.keyCtx());
        defer self.showPills();
        switch (outcome) {
            .pass, .forward => {
                if (outcome == .forward) self.forwarded = outcome.forward;
                self.lua_key = if (outcome == .forward and outcome.forward.lua and outcome.forward.prefix.len == 0) keycode else null;
                self.passOn(keycode, typed_in);
                return 0;
            },
            .run => |b| {
                if (b.run()) |r| self.run(r) else self.runNamed(b.action, b.parsedArgs(), b.args, "key");
                self.presses.ran();
            },
            .wait, .swallow, .cancel, .exit_mode => {},
        }
        if (keycode < self.consumed.capacity()) self.consumed.set(keycode);
        return 1;
    }

    fn popoverKey(_: *c.GtkEventControllerKey, _: c.guint, keycode: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.passOn(keycode, null);
        return 0;
    }

    fn togglesPalette(self: *Window, p: keymap.Press) bool {
        const b = self.keymap.first(p, self.keyCtx()) orelse return false;
        return std.mem.eql(u8, b.action, actions.spec(.palette_toggle).name);
    }

    fn passOn(self: *Window, keycode: c.guint, to: ?api.BlockId) void {
        if (keycode < self.passed.capacity()) self.passed.set(keycode);
        self.passed_to = to;
    }

    fn paneWithKeys(self: *Window) ?api.BlockId {
        const focus = c.gtk_window_get_focus(@ptrCast(self.window)) orelse return null;
        for (self.tabs.terms()) |f| if (f.term) |t| if (t.area == focus) return t.pane.block;
        return null;
    }

    fn typedPane(self: *Window, tab: *const api.Window) ?api.BlockId {
        if (self.paneWithKeys()) |b| if (tab.holds(b)) return b;
        return tab.focused_block_id;
    }

    /// Whether a text field has the keyboard and the press types in it: no
    /// modifier but Shift, and no function key. Such a press never reaches a
    /// mode or a sequence.
    fn typingInField(self: *Window, p: keymap.Press) bool {
        if (p.ctrl or p.alt or p.super or keymap.isFunctionKey(p.name)) return false;
        const focus = c.gtk_window_get_focus(@ptrCast(self.window)) orelse return false;
        return c.g_type_check_instance_is_a(@ptrCast(focus), c.gtk_text_get_type()) != 0;
    }

    /// The pill on the focused pane: the hint pill while a sequence waits
    /// and hints are on, else the newest mode's pill, else none.
    fn showPills(self: *Window) void {
        if (!self.presses.waiting()) self.hints_open = false;
        const want: PillShown = .{
            .block = self.tabs.focused,
            .frame = if (self.tabs.focused) |b| self.tabs.frames.get(b) else null,
            .lead = if (self.presses.waiting() and self.cfg.config.keyboard.sequence_hints) self.presses.lead else null,
            .depth = self.presses.prefix_len,
            .open = self.hints_open,
            .mode = if (self.presses.mode_len > 0) self.presses.modes[self.presses.mode_len - 1].name.ptr else null,
            .modes = self.presses.mode_len,
        };
        if (std.meta.eql(want, self.pill_shown)) return;
        if (self.pill_shown.block) |was| if (self.tabs.frames.get(was)) |f| self.releasePill(f);
        self.pill_shown = want;
        const f = want.frame orelse return;
        if (want.lead == null and want.mode == null) return;
        f.keyed = true;
        f.pill.click = .{ .ctx = self, .func = showKeys };
        var labels: [64][32]u8 = undefined;
        var segs: [64]pill.Segment = undefined;
        var n: usize = 0;
        if (want.lead != null) {
            for (self.presses.prefix()) |k| {
                segs[n] = .{ .text = keymap.label(k, &labels[n]), .style = .key };
                n += 1;
            }
            if (!want.open) {
                segs[n] = .{ .text = "Show Keys", .style = .button };
                return f.pill.set(segs[0 .. n + 1], .bottom_centre);
            }
            var hints: [32]press.Hint = undefined;
            var rows_buf: [32]pill.Row = undefined;
            var titles: [32][96]u8 = undefined;
            const next = press.next(&self.presses, &self.keymap, self.keyCtx(), &hints);
            for (next, 0..) |h, i| rows_buf[i] = .{
                .title = if (h.more) std.fmt.bufPrint(&titles[i], "{s}\u{2026}", .{h.title}) catch h.title else h.title,
                .key = keymap.label(h.key, &labels[n + i]),
            };
            return f.pill.setPanel(segs[0..n], &.{ .{ .text = press.esc, .style = .key }, .{ .text = "Cancel" } }, rows_buf[0..next.len]);
        }
        var groups: [press.max_modes]press.Group = undefined;
        const view = press.modeView(&self.presses, &self.keymap, &groups) orelse return self.releasePill(f);
        segs[0] = .{ .text = view.name, .style = .name };
        n = 1;
        for (view.groups) |grp| {
            for (grp.keys[0..grp.len]) |k| {
                segs[n] = .{ .text = keymap.label(k, &labels[n]), .style = .key };
                n += 1;
            }
            if (grp.esc) {
                segs[n] = .{ .text = press.esc, .style = .key };
                n += 1;
            }
            segs[n] = .{ .text = grp.title };
            n += 1;
        }
        f.pill.set(segs[0..n], .bottom_centre);
    }

    fn releasePill(self: *Window, f: *@import("tab_area.zig").Frame) void {
        if (!f.keyed) return;
        f.keyed = false;
        f.pill.hide();
        const h = self.tabsHost() orelse return;
        settleNotice(f, h, self.start.state);
    }

    fn showKeys(ctx: *anyopaque) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (!self.presses.waiting()) return;
        self.hints_open = true;
        self.showPills();
    }

    fn paletteShown(self: *Window) void {
        if (c.gtk_widget_get_visible(self.palette.root) == 0) return;
        self.presses.cancel();
        self.showPills();
    }

    fn windowKeyUp(_: *c.GtkEventControllerKey, _: c.guint, keycode: c.guint, _: c.GdkModifierType, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        if (keycode < self.consumed.capacity()) self.consumed.unset(keycode);
        if (keycode < self.passed.capacity()) self.passed.unset(keycode);
        if (self.swallowed == keycode) self.swallowed = null;
    }

    /// What availability reads at a press: the shown host, session and tab,
    /// and whether another host is up.
    pub fn keyCtx(self: *Window) actions.Ctx {
        const h = self.shownHost() orelse self.store.ownHost() orelse return .{};
        const other_up = for (self.store.hosts.items) |o| {
            if (o != h and o.isUp()) break true;
        } else false;
        const shown = if (self.tabs.focused) |id| self.tabs.frames.get(id) else null;
        const screen = if (shown) |fr| fr.term != null else false;
        const finding = if (shown) |fr| fr.find.box != null else false;
        if (!h.isUp()) return .{ .other_host_up = other_up, .screen = screen, .finding = finding };
        const at = self.here() orelse return .{ .host_up = true, .other_host_up = other_up, .session = self.place.session != null, .screen = screen, .finding = finding };
        const focused = if (at.win.focused_block_id) |id| at.win.block(id) else null;
        const floating = for (at.win.layerList()) |l| {
            if (!l.isTiled()) break true;
        } else false;
        return .{ .host_up = true, .other_host_up = other_up, .session = true, .focused_creator = if (focused) |b| b.creator_name else null, .screen = screen, .floating = floating, .finding = finding, .panes = @intCast(at.win.blockCount()) };
    }

    /// Runs an action from its chord or the palette, with its arguments: Go
    /// to Tab's number and Send Key's key.
    pub fn run(self: *Window, r: prompts.Run) void {
        const old = watch.main.mark.label(.action, 0);
        defer watch.main.mark.back(old);
        const action = actions.under(self.cfg.config.sidebar.layout, r.action) orelse return;
        if (r.theirs and actions.personal(action)) return;
        if (action == .navigate_back or action == .navigate_forward) return self.navigate(action == .navigate_back, !r.remote);
        if (!r.remote and action != .palette_toggle) self.history.moved();
        defer self.syncHistory();
        if (!r.remote and actions.movesOn(action)) self.endFollow();
        switch (action) {
            .palette_toggle => return self.askActions(r.theirs),
            .sidebar_toggle => return self.toggleSidebar(),
            .toolbar_layout_toggle => return self.commit("sidebar.layout", if (self.above()) .left else .above),
            .toolbar_reveal => {
                self.title_row.reveal(self.clock());
                return self.titleTick();
            },
            .fullscreen_toggle => {
                const win: *c.GtkWindow = @ptrCast(self.window);
                if (c.gtk_window_is_fullscreen(win) != 0) c.gtk_window_unfullscreen(win) else c.gtk_window_fullscreen(win);
                return;
            },
            .session_switch => return self.askSessions(),
            .go_to => return self.askAnything(1),
            .view_activity => return self.askAnything(2),
            .session_new_on_host => return self.askHosts(),
            .host_add => return self.askAddHost(),
            .microphone, .speaker => return self.askHostPick(action),
            .host_switch, .host_disconnect, .host_connect, .host_remove, .host_edit => {
                const name = r.host orelse return self.askHostPick(action);
                if (hosts.named(self.store, name)) |h| self.hostDo(action, h, !r.remote);
                return;
            },
            .session_select => return self.select(r),
            .session_refresh => {
                for (self.store.hosts.items) |h| if (h.isUp()) h.refresh();
                return;
            },
            .session_next, .session_previous => {
                const picks = rows.sessionPicks(self.arena.allocator(), self.rowsInput()) catch return;
                const p = rows.stepSession(picks, action == .session_next) orelse return;
                if (!r.remote) return self.go(.{ .session = .{ .host = p.host.handle, .session = p.session } }, true);
                ask(p.host, self.showSessionBy(p.host, p.session, false));
                return self.refresh();
            },
            .window_close => return self.closeSoon(),
            .close_any => {
                const at = self.here();
                if (at == null and self.place.session != null) if (self.shownHost()) |h| if (!self.showsNoTabs(h)) return c.gtk_widget_error_bell(self.window);
                const pane = if (at) |held| r.block orelse held.win.focused_block_id else null;
                return switch (actions.closes(pane != null, at != null)) {
                    .pane => self.run(.{ .action = .close, .remote = r.remote, .block = r.block }),
                    .tab => self.run(.{ .action = .tab_close, .remote = r.remote }),
                    .window => self.closeSoon(),
                };
            },
            .filter_focus => {
                if (!self.choices.sidebar) self.toggleSidebar();
                _ = c.gtk_widget_grab_focus(self.sidebar.filter);
                return;
            },
            .activity_toggle => return self.showActivity(self.choices.mode != .activity),
            .activity_by_priority, .activity_by_session => {
                self.choices.set(.by, if (action == .activity_by_session) .session else .priority);
                return self.showActivity(true);
            },
            .font_increase, .font_decrease, .font_reset => return self.stepFont(action),
            .pane_stats_toggle => return self.stats.toggle(self),
            .notice_dismiss => return self.toasts.dismissNewest(),
            .notice_details => return self.toasts.openNewest(),
            .config_reload => return self.reloadConfig(),
            .config_copy_path => return self.copyConfigPath(),
            .version_copy => return self.copyAbout(false),
            .debug_copy => return self.copyAbout(true),
            .settings => return self.openSettings(null),
            .diagnostics => return self.openSettings(.diagnostics),
            .agents_setup => return self.setUpAgents(),
            .shortcuts_edit => return self.askShortcuts(),
            .theme_change => return self.askThemes(),
            .theme_import => return self.importTheme(),
            .appearance_switch => return self.switchAppearance(r.mode),
            .mode_enter => {
                _ = self.presses.enter(&self.keymap, r.name orelse return, r.once);
                return self.showPills();
            },
            .mode_exit => {
                self.presses.exit();
                return self.showPills();
            },
            .mode_exit_all => {
                self.presses.exitAll();
                return self.showPills();
            },
            .tab_goto => if (r.index) |n| return self.goToNumber(n, !r.remote),
            .session_new => {
                const h = self.shownHost() orelse self.store.ownHost() orelse return;
                return self.newSession(h, null, !r.remote);
            },
            .undo_close => {
                self.undo = .{ .pressed_ns = self.store.now(), .picked = !r.remote };
                if (self.closed_on.items.len > 0 and self.closed_on.items[0].at_ns == 0) _ = self.closed_on.orderedRemove(0);
                if (self.shownHost()) |h| self.closed_on.insert(self.alloc, 0, .{ .host = h.handle, .at_ns = 0 }) catch return;
                return self.undoNext(false);
            },
            .forward_port => return self.forwardPort(),
            else => {},
        }
        const h = (if (r.on) |on| on.host else self.shownHost()) orelse return;
        // An action that reads only the pane's screen or the local clipboard
        // runs with the host down too, the pane keeping its screen.
        if (!h.isUp() and !actions.spec(action).needs.onScreen()) return;
        const s = if (r.on) |on| on.session else self.place.session orelse return;
        const row = if (r.on) |on| on.row else null;
        switch (action) {
            .session_rename => return self.askText(.{ .rename_session = .{ .host = h.handle, .session = s } }, "Rename Session", if (h.session(s)) |held| held.label else ""),
            .session_close => return self.closeAsking(.{ .host = h.handle, .session = s, .subject = .session }, row, r.remote),
            .session_collapse, .session_expand => return self.fold(.{ .session = .{ .host = h, .session = s, .to = action == .session_collapse } }),
            .session_collapse_others => return self.fold(.{ .others = .{ .host = h, .session = s } }),
            .tab_new => return self.newTabIn(h, s, r.block, !r.remote),
            else => {},
        }
        const at = self.hereOn(r.on) orelse return;
        const windows = at.v.windowList();
        const i = at.v.windowIndex(at.w) orelse return;
        switch (action) {
            .tab_close => return self.closeAsking(.{ .host = h.handle, .session = s, .subject = .tab, .window = at.w }, row, r.remote),
            .tab_close_others => return self.closeAsking(.{ .host = h.handle, .session = s, .subject = .other_tabs, .window = at.w }, null, r.remote),
            .tab_rename => return self.renameTab(h, s, at.w),
            .tab_next => return self.showWindow(at, windows[(i + 1) % windows.len].window_id, !r.remote),
            .tab_previous => return self.showWindow(at, windows[(i + windows.len - 1) % windows.len].window_id, !r.remote),
            .tab_goto => return self.askTabs(at, .rows, "Go to Tab", null),
            .tab_move_backward, .tab_move_forward => return moveWindow(h, s, at.w, action == .tab_move_backward),
            .tab_mute, .tab_unread => return self.markTab(action, h, s, at.w),
            .quick_look => return self.previewFile(h, s, at.w),
            .balance => {
                _ = self.balance(h, s, at.win, null, &.{});
                return;
            },
            .focus_left, .focus_right, .focus_up, .focus_down => {
                activate(at);
                _ = h.callWith("session.focus_direction", .{ .session_id = s, .direction = @tagName(direction(action)) }, .none);
                return;
            },
            .focus_next, .focus_previous => {
                activate(at);
                _ = h.callWith(if (action == .focus_next) "session.focus_next_pane" else "session.focus_previous_pane", .{ .session_id = s, .wrap = true }, .none);
                return;
            },
            .minimize_all_floating => {
                const hide = float.hidesAll(at.win);
                var last: ?api.LayerId = null;
                for (at.win.layerList()) |l| if (!l.isTiled() and l.minimized() != hide) {
                    _ = h.callWith("session.set_layer_state", .{ .session_id = s, .layer_id = l.layer_id, .state = if (hide) "minimized" else "normal" }, .{ .act = .pane });
                    last = l.layer_id;
                };
                if (!hide) if (last) |id| {
                    _ = h.callWith("session.set_layer_state", .{ .session_id = s, .layer_id = id, .state = "normal", .focus = true }, .{ .act = .pane });
                };
                return;
            },
            .new_floating => {
                const from = if (r.block orelse at.win.focused_block_id) |b| h.factsOf(b) else null;
                const owner = self.callWaiting(h, .follow, "session.new_layer", .{ .session_id = s, .window_id = at.w, .bounds = float_bounds, .layout = new_terminal.shell(h, self.cfg.config.terminal, new_terminal.startDir(from)), .focus = true }, .pane) orelse return;
                return if (!r.remote and std.meta.eql(self.tabs.window, at.w)) self.followOn(h, owner, s, true, true);
            },
            else => {},
        }
        const f = r.block orelse (if (r.remote) at.win.focused_block_id else self.typedPane(at.win)) orelse return;
        const layer = at.win.layerOf(f) orelse return;
        if (!actions.spec(action).needs.fits(self.keyCtx())) return c.gtk_widget_error_bell(self.window);
        switch (action) {
            .split_left, .split_right, .split_up, .split_down, .split_auto => {
                const wh = self.tabs.size();
                const d = if (action != .split_auto) direction(action) else layout.bestFit(layout.plan(self.arena.allocator(), at.win) catch return, f, wh[0], wh[1]) orelse return;
                const across = d == .left or d == .right;
                const before = d == .left or d == .up;
                self.callOwing(h, "session.new_split", .{ .session_id = s, .anchor_id = f, .direction = if (across) "horizontal" else "vertical", .side = if (before) "before" else "after", .layout = new_terminal.shell(h, self.cfg.config.terminal, new_terminal.startDir(h.factsOf(f))), .focus = true }, s, .{ at.w, null }, !r.remote and std.meta.eql(self.tabs.window, at.w));
            },
            // Move Pane swaps the pane with its neighbour: only the two move,
            // and the splits keep their sizes.
            .move_left, .move_right, .move_up, .move_down => {
                const p = layout.plan(self.arena.allocator(), at.win) catch return;
                const other = layout.neighbour(p, f, direction(action)) orelse return c.gtk_widget_error_bell(self.window);
                _ = h.callWith("session.swap_blocks", .{ .session_id = s, .block_id = f, .other_block_id = other }, .{ .act = .pane });
            },
            .move_to_new_tab => {
                if (!actions.spec(.move_to_new_tab).needs.holds(self.keyCtx()) or self.away != null) return c.gtk_widget_error_bell(self.window);
                self.sendAway(h, s, f, at.w, !r.remote, null);
            },
            .go_to_directory => return self.goToDirectory(h, s, f, r.theirs),
            .float => {
                if (layer.isTiled()) {
                    return self.callOwing(h, "session.float_block", .{ .session_id = s, .block_id = f, .bounds = float_bounds }, s, .{ at.w, null }, false);
                }
                const tiled = at.win.tiled() orelse return;
                const blocks = tiled.blockList();
                if (blocks.len == 0) return c.gtk_widget_error_bell(self.window);
                const anchor = blocks[blocks.len - 1].block_id orelse return;
                self.callOwing(h, "session.move_block", .{ .session_id = s, .block_id = f, .anchor_block_id = anchor, .direction = "horizontal", .side = "after" }, s, .{ at.w, null }, false);
            },
            .minimize_floating => {
                if (!layer.isTiled()) {
                    _ = h.callWith("session.set_layer_state", .{ .session_id = s, .layer_id = layer.layer_id, .state = "minimized" }, .{ .act = .pane });
                    return;
                }
                var last: ?api.LayerId = null;
                for (at.win.layerList()) |l| if (l.minimized()) {
                    last = l.layer_id;
                };
                const id = last orelse return c.gtk_widget_error_bell(self.window);
                _ = h.callWith("session.set_layer_state", .{ .session_id = s, .layer_id = id, .state = "normal", .focus = true }, .{ .act = .pane });
            },
            .zoom => _ = h.callWith("session.zoom_block", .{ .session_id = s, .block_id = f }, .{ .act = .pane }),
            .resize => {
                const d = std.meta.stringToEnum(layout.Direction, r.direction orelse return) orelse return;
                const n = layout.nudge(at.win, f, d, @intCast(std.math.clamp(r.amount orelse 5, 1, 90))) orelse return;
                resize(h, s, n);
            },
            .close => self.closeAsking(.{ .host = h.handle, .session = s, .subject = .pane, .window = at.w, .block = f }, null, r.remote),
            .close_others => self.closeAsking(.{ .host = h.handle, .session = s, .subject = .other_panes, .window = at.w, .block = f }, null, r.remote),
            .rename => {
                const b = at.win.block(f) orelse return;
                self.askText(.{ .rename_pane = .{ .host = h.handle, .session = s, .block = f } }, "Rename Pane", b.label);
            },
            .move_to_tab => self.askTabs(at, .{ .move_to_tab = .{ .host = h.handle, .session = s, .block = f } }, "Move Pane to Tab…", at.w),
            .send_key => {
                var name: [24]u8 = undefined;
                const event = keymap.keyEvent(keymap.parseKey(r.key orelse return) orelse return, &name) orelse return;
                if (!r.remote) {
                    self.store.typedIn(h, f);
                    self.followLive(f);
                }
                var mods: [keys.Mods.max_text]u8 = undefined;
                var consumed: [keys.Mods.max_text]u8 = undefined;
                _ = h.callWith("block.event", .{ .session_id = s, .block_id = f, .event = .{ .type = "key", .payload = keys.payload(event, &mods, &consumed) } }, .none);
            },
            .find_open => if (self.tabs.frames.get(f)) |fr| self.openFind(fr, null),
            .copy_mode_enter, .copy_mode_exit => if (self.tabs.frames.get(f)) |fr| if (fr.term) |t| t.pane.send(if (action == .copy_mode_enter) .copy_enter else .copy_exit),
            .copy, .select_all, .page_up, .page_down, .prompt_previous, .prompt_next, .find_next, .find_previous => if (self.tabs.frames.get(f)) |fr| if (fr.term) |t| t.pane.send(switch (action) {
                .select_all => .select_all,
                .find_next, .find_previous => .{ .find_step = if (action == .find_next) 1 else -1 },
                .page_up, .page_down => .{ .page = if (action == .page_up) -1 else 1 },
                .prompt_previous, .prompt_next => .{ .prompt = if (action == .prompt_previous) -1 else 1 },
                else => .{ .copy = .{} },
            }),
            .pane_header_reveal => self.tabs.revealHeader(f),
            .pane_stats_check => if (self.tabs.frames.get(f)) |fr| if (fr.term) |t| self.stats.startCheck(self, h, s, t),
            .insert_path => self.openInsertPath(h, s, f),
            .insert_file, .insert_photo => self.insertFiles(.{ .host = h.handle, .block = f }, action == .insert_photo),
            .copy_id => {
                self.setClipboard(&f.text());
                self.toasts.show(transfers.block_id_copied);
            },
            .paste => {
                if (!r.remote and r.block == null and self.typesAhead()) {
                    self.ahead.takesPaste() catch return;
                    return self.settleFollow();
                }
                self.take(f);
                if (!r.remote) self.store.typedIn(h, f);
                upload_paste.paste(self.alloc, c.gtk_widget_get_clipboard(self.window).?, .{ .host = h.handle, .block = f, .drop = drops.wayOf(h, s, f) == .drop }, self.launches, .{ .ctx = self, .func = arrived });
            },
            else => {},
        }
    }

    fn fontPixels(self: *const Window) u16 {
        return prefs.fontPixels(self.cfg.config.font.size, self.choices.font_step);
    }

    fn stepFont(self: *Window, action: actions.Action) void {
        const want: i16 = switch (action) {
            .font_increase => self.choices.font_step + 1,
            .font_decrease => self.choices.font_step - 1,
            else => 0,
        };
        self.choices.set(.font_step, prefs.fontStep(self.cfg.config.font.size, want));
        for (self.tabs.terms()) |f| if (f.term) |t| t.setFontPixels(self.fontPixels());
    }

    fn filterEvent(self: *Window, event: sidebar_mod.FilterEvent) void {
        switch (event) {
            .changed => self.refresh(),
            .stopped, .leave => self.tabs.grab(),
            .down => if (rows.pick(self.listed)) |row| {
                _ = self.sidebar.focusRow(row.key);
            },
            .picked => {
                const target = (rows.pick(self.listed) orelse return).target;
                self.sidebar.clearFilter();
                self.go(target, true);
                self.tabs.grab();
            },
        }
    }

    /// A row's menu, its items decided by desk from the row's place: a
    /// tab row's or an Activity row's, or a session heading's.
    fn rowMenu(self: *Window, key: rows.Key, at: popover.Anchor) void {
        const row = rows.find(self.listed, key) orelse return;
        const buf = &self.menu_items;
        switch (row.target) {
            .tab => |t| {
                const h = self.store.host(t.host) orelse return;
                const ctx_ = self.tabCtx(h, t.session, t.window, row.menu == .item) orelse return;
                self.openMenu(at, .{ .host = t.host, .session = t.session, .window = t.window, .block = t.block, .row = key }, actions.tabMenu(buf, ctx_));
            },
            .session => |t| {
                const h = self.store.host(t.host) orelse return;
                const i = h.sessionIndex(t.session) orelse return;
                self.openMenu(at, .{ .host = t.host, .session = t.session, .row = key }, actions.sessionMenu(buf, i == 0, i + 1 == h.sessions.items.len, if (self.above()) .{ .microphone = self.audio.lines.anywhere(.microphone), .speaker = self.audio.lines.anywhere(.speaker) } else .{}));
            },
            .host => |handle| {
                const h = self.store.host(handle) orelse return;
                self.openMenu(at, .{ .host = handle }, hosts.hostMenu(buf, h, .{ .microphone = self.audio.lines.item(h, .microphone), .speaker = self.audio.lines.item(h, .speaker) }));
            },
            .none, .block => {},
        }
    }

    /// What a tab's menu reads: its place in the session's order, its marks,
    /// whether it can move into the shown tab, and the host's other
    /// sessions, their words kept with the menu.
    fn tabCtx(self: *Window, h: *store_mod.Host, s: api.SessionId, w: api.WindowId, activity: bool) ?actions.TabCtx {
        const v = h.view(s) orelse return null;
        const win = v.window(w) orelse return null;
        const i = v.windowIndex(w) orelse return null;
        const shown = self.hereOn(null);
        self.menu_choices.clearRetainingCapacity();
        self.menu_choices.ensureTotalCapacity(self.alloc, h.sessions.items.len) catch return null;
        for (h.sessions.items) |held| {
            if (held.id.eql(s)) continue;
            self.menu_choices.appendAssumeCapacity(.{ .label = held.label, .session = held.id });
        }
        return .{
            .muted = self.attention.isMuted(h, win),
            .marked = self.attention.marked(h, win),
            .activity = activity,
            .first = i == 0,
            .last = i + 1 == v.windowList().len,
            .joins_shown_tab = if (shown) |at| at.h == h and !at.w.eql(w) else false,
            .others = self.menu_choices.items,
            .layout = self.cfg.config.sidebar.layout,
        };
    }

    fn paneMenu(self: *Window, b: api.BlockId, at: popover.Anchor) void {
        const shown = self.here() orelse return;
        const l = shown.win.layerOf(b) orelse return;
        self.openMenu(at, .{ .host = shown.h.handle, .session = shown.s, .window = shown.w, .block = b }, actions.paneMenu(&self.menu_items, .{ .floating = !l.isTiled() }));
    }

    /// A pane header's button: a press, so it takes the pane, and its
    /// action runs on that pane.
    fn paneAct(self: *Window, b: api.BlockId, a: actions.Action) void {
        const at = self.here() orelse return;
        self.take(b);
        self.run(.{ .action = a, .block = b, .on = .{ .host = at.h, .session = at.s, .window = at.w } });
    }

    fn paneEvent(ctx: *anyopaque, b: api.BlockId, event: pane_header.Event) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        switch (event) {
            .focus => focusBlock(ctx, b),
            .menu => |at| self.paneMenu(b, at),
            .act => |action| self.paneAct(b, action),
            .sidebar => self.toggleSidebar(),
            .uploads => self.openUploads(b),
            .title => |inside| self.hovered(.{ .pane = b }, inside),
        }
    }

    fn openUploads(self: *Window, b: api.BlockId) void {
        const host = self.tabs.host orelse return;
        const frame = self.tabs.frames.get(b) orelse return;
        self.dropUploadsPopover();
        self.uploads_popover = UploadsPopover.init(self.alloc, .{ .host = host, .block = b });
        const view = &self.uploads_popover.?;
        g.connect(view.clear, "clicked", g.bind(Window, Window.clearUploads), self);
        self.popovers.openAsk(.{ .widget = frame.header.uploads }, view.box);
        self.showUploads();
    }

    fn dropUploadsPopover(self: *Window) void {
        const view = if (self.uploads_popover) |*held| held else return;
        view.deinit();
        self.uploads_popover = null;
    }

    fn clearUploads(self: *Window) void {
        const view = self.uploads_popover orelse return;
        self.uploaded.clear(self.alloc, view.pane, self.runningUploads()) catch return;
        self.showUploads();
    }

    fn runningUpload(u: *const Upload) ?desk_uploads.Running {
        if (u.job != .sending or u.job.sending.kind != .raw) return null;
        return .{ .serial = u.serial, .pane = .{ .host = u.to.host, .block = u.to.block }, .files = u.job.sending.files, .progress = u.shown };
    }

    fn runningUploads(self: *Window) []const desk_uploads.Running {
        var out: std.ArrayList(desk_uploads.Running) = .empty;
        for (self.uploads.items) |*u| if (runningUpload(u)) |held| out.append(self.arena.allocator(), held) catch break;
        return out.items;
    }

    fn showUploads(self: *Window) void {
        const running = self.runningUploads();
        if (self.tabs.host) |host| for (self.tabs.frames.keys(), self.tabs.frames.values()) |block, frame| frame.header.setUploads((self.uploaded.rows(self.arena.allocator(), .{ .host = host, .block = block }, running) catch continue).len > 0);
        const view = if (self.uploads_popover) |*held| held else return;
        if (self.popovers.asked() != view.box) return self.dropUploadsPopover();
        const rows_of = self.uploaded.rows(self.arena.allocator(), view.pane, running) catch return;
        if (rows_of.len == 0 or self.tabs.host != view.pane.host or !self.tabs.frames.contains(view.pane.block)) return self.popovers.close(.ask);
        view.draw(rows_of);
    }

    fn lightUploads(self: *Window) void {
        for (self.tabs.frames.values()) |frame| g.setClass(frame.header.uploads, "nom-held", self.popovers.holds(frame.header.uploads));
    }

    fn paneChord(ctx: *anyopaque, a: actions.Action, buf: []u8) []const u8 {
        const self: *Window = @ptrCast(@alignCast(ctx));
        return self.keymap.chordOf(actions.spec(a).name, buf);
    }

    /// A menu on target, its items desk built in menu_items: a host row's
    /// menu has no session, its items act on the host.
    fn openMenu(self: *Window, at: popover.Anchor, target: MenuTarget, items: []const actions.MenuItem) void {
        self.menu_target = target;
        self.menu_len = items.len;
        self.popovers.openMenu(at, self.menu_items[0..self.menu_len], &self.keymap, .{ .ctx = self, .func = menuPicked });
    }

    fn menuPicked(ctx: *anyopaque, pick: popover.Pick) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (pick.item >= self.menu_len) return;
        const item = self.menu_items[pick.item];
        const t = self.menu_target orelse return;
        const h = self.store.host(t.host) orelse return;
        const session = t.session orelse return switch (item.do) {
            .action => |a| self.hostDo(a, h, true),
            .audio => |flavor| _ = self.audio.lines.turn(t.host, flavor, !item.ticked.?),
            else => {},
        };
        if (!h.isUp()) return;
        switch (item.do) {
            .action => |a| self.run(.{ .action = a, .block = t.block, .on = .{ .host = h, .session = session, .window = t.window, .row = t.row } }),
            .session_up, .session_down => moveSession(h, session, item.do == .session_up),
            .into_current => self.moveInto(h, session, t.window orelse return),
            .reset => _ = h.screenCall("reset", session, t.block orelse return, api.NoArgs{}, .{ .act = .pane }),
            .hosts_all, .hosts_online, .host_pick, .audio => {},
            .to_session => {
                const j = pick.choice orelse return;
                if (j >= item.choices.len) return;
                const to = item.choices[j].session;
                const w = t.window orelse return;
                const block = if (self.here()) |at| if (at.h == h and at.w.eql(w)) anchorOf(at.win) else null else null;
                if (block == null) _ = h.callWith("session.transfer_window", .{ .session_id = session, .window_id = w, .to_session_id = to }, .{ .act = .tab_move }) else self.callFollow(h, "session.transfer_window", .{ .session_id = session, .window_id = w, .to_session_id = to, .focus = true }, to, .tab_move, true);
                if (block) |b| if (self.follow) |*f| {
                    f.window = w;
                    f.arrival = .{ .block = b };
                };
            },
        }
    }

    /// What a fold acts on: a host's sessions, a session's tabs (folded or
    /// not), or every session of a host but one.
    const Fold = union(enum) {
        host: *store_mod.Host,
        session: struct { host: *store_mod.Host, session: api.SessionId, to: ?bool = null },
        others: struct { host: *store_mod.Host, session: api.SessionId },
    };

    fn fold(self: *Window, what: Fold) void {
        const done = switch (what) {
            // Folds are kept by host key: a host without one has none.
            .host => |h| self.collapsed.toggleHost(self.alloc, h.key orelse return),
            .session => |t| if (t.to) |to| self.collapsed.set(self.alloc, t.host.key orelse return, t.session, to) else self.collapsed.toggleSession(self.alloc, t.host.key orelse return, t.session),
            .others => |t| self.collapsed.others(self.alloc, t.host, t.session),
        };
        done catch return;
        self.refresh();
    }

    fn rowFold(self: *Window, key: rows.Key) void {
        if (key.kind == .host_group) return self.togglePaused();
        const row = rows.find(self.listed, key) orelse return;
        if (row.fold == .none) return;
        switch (row.target) {
            .host => |handle| self.fold(.{ .host = self.store.host(handle) orelse return }),
            .session => |t| self.fold(.{ .session = .{ .host = self.store.host(t.host) orelse return, .session = t.session } }),
            else => {},
        }
    }

    fn rowAdd(self: *Window, key: rows.Key) void {
        switch ((rows.find(self.listed, key) orelse return).target) {
            .session => |t| self.newTabIn(self.store.host(t.host) orelse return, t.session, null, true),
            else => {},
        }
    }

    fn newTabIn(self: *Window, h: *store_mod.Host, s: api.SessionId, named: ?api.BlockId, picked: bool) void {
        if (!h.isUp()) return;
        const win = if (h.view(s)) |v| if (self.place.tab(v)) |w| v.window(w) else null else null;
        const from = named orelse if (win) |held| held.focused_block_id else null;
        self.callFollow(h, "session.new_window", .{ .session_id = s, .layout = new_terminal.shell(h, self.cfg.config.terminal, new_terminal.startDir(if (from) |b| h.factsOf(b) else null)), .focus = true }, s, .tab_new, picked);
    }

    fn moveWindow(h: *store_mod.Host, s: api.SessionId, w: api.WindowId, up: bool) void {
        const v = h.view(s) orelse return;
        const windows = v.windowList();
        const i = v.windowIndex(w) orelse return;
        const before: ?api.WindowId = switch (actions.moveTo(windows.len, i, up)) {
            .stays => return,
            .before => |j| windows[j].window_id,
            .last => null,
        };
        _ = h.callWith("session.move_window", .{ .session_id = s, .window_id = w, .before_window_id = before }, .{ .act = .tab_move });
    }

    /// Move Session Up or Down in the host's order. The control connection
    /// is attached to every session (session.attach_all), as session.move
    /// asks, so no session is shown for it.
    fn moveSession(h: *store_mod.Host, s: api.SessionId, up: bool) void {
        const list = h.sessions.items;
        const i = h.sessionIndex(s) orelse return;
        const before: ?api.SessionId = switch (actions.moveTo(list.len, i, up)) {
            .stays => return,
            .before => |j| list[j].id,
            .last => null,
        };
        _ = h.callWith("session.move", .{ .session_id = s, .before_session_id = before }, .{ .act = .session_move });
    }

    /// Mute Tab and Mark as Unread flip the tab's mark, kept in prefs.json.
    fn markTab(self: *Window, a: actions.Action, h: *store_mod.Host, s: api.SessionId, w: api.WindowId) void {
        const win = (h.view(s) orelse return).window(w) orelse return;
        const tab: status.TabKey = .{ .host = h.key orelse return, .window = w };
        if (a == .tab_mute) {
            self.attention.toggleMute(self.alloc, h, win) catch return;
        } else if (self.attention.marked(h, win)) {
            self.attention.markRead(h, win);
        } else self.attention.markUnread(self.alloc, tab) catch return;
        self.refresh();
    }

    /// Move into Current Tab: the tab's blocks join the shown tab, the
    /// first after its focused block, each next after the one before.
    fn moveInto(self: *Window, h: *store_mod.Host, s: api.SessionId, w: api.WindowId) void {
        const at = self.here() orelse return;
        if (at.h != h or at.w.eql(w)) return;
        const win = (h.view(s) orelse return).window(w) orelse return;
        const anchor = anchorOf(at.win) orelse return;
        if (self.into != null) return c.gtk_widget_error_bell(self.window);
        self.into_blocks.clearRetainingCapacity();
        for (win.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| self.into_blocks.append(self.alloc, id) catch return;
        const owner = self.wait(.into) orelse return;
        self.into = .{ .host = h.handle, .owner = owner, .session = at.s, .window = at.w, .anchor = anchor };
        if (at.s.eql(s)) return self.moveNextInto();
        if (h.callWith("session.transfer_window", .{ .session_id = s, .window_id = w, .to_session_id = at.s }, .{ .reply = .{ .owner = owner, .act = .pane } }) == null) self.endInto();
    }

    fn awayAnswered(self: *Window, m: *Away, o: store_mod.Outcome) bool {
        const h = self.store.host(m.host) orelse {
            self.endAway();
            return false;
        };
        if (m.placeholder == null) {
            const answer = if (o.ok()) api.parse(typeahead.Answer, self.arena.allocator(), o.text()) catch typeahead.Answer{} else typeahead.Answer{};
            m.window = answer.window_id;
            m.placeholder = answer.made().block;
            if (m.window == null or m.placeholder == null) {
                self.endAway();
                return false;
            }
            if (h.callWith("session.move_block", .{ .session_id = m.session, .block_id = m.block, .anchor_block_id = m.placeholder.?, .direction = "horizontal", .side = "after" }, .{ .reply = .{ .owner = m.owner, .act = .pane } }) == null) {
                _ = h.callWith("block.close", .{ .session_id = m.session, .block_id = m.placeholder.? }, .{ .act = .pane });
                self.endAway();
            }
            return false;
        }
        _ = h.callWith("block.close", .{ .session_id = m.session, .block_id = m.placeholder.? }, .{ .act = .pane });
        const session = m.session;
        const block = m.block;
        const window = m.window.?;
        const from = m.from;
        const picked = m.picked;
        const then = m.then;
        self.endAway();
        if (!o.ok()) return false;
        if (self.cfg.config.panes.autobalance) self.owe(session, .{ from, null }, o.text());
        if (then) |move| self.transferTab(h, session, window, move) else self.showMoved(h, session, window, .{ .block = block, .alone = true }, picked);
        return true;
    }

    fn endAway(self: *Window) void {
        if (self.away) |m| self.unwait(m.owner);
        self.away = null;
    }

    fn moveToTab(self: *Window, s: api.SessionId, b: api.BlockId, to: rows.Tab) void {
        const h = self.store.host(to.host) orelse return;
        const held = (h.view(s) orelse return).windowOf(b) orelse return;
        const from = held.window_id orelse return;
        const beside = anchorOf((h.view(to.session) orelse return).window(to.window) orelse return) orelse return;
        const move: Move = .{ .block = b, .to = to, .beside = beside };
        if (to.session.eql(s)) return self.joinTab(h, move, from);
        if (held.blockCount() == 1) return self.transferTab(h, s, from, move);
        if (self.away != null) return c.gtk_widget_error_bell(self.window);
        self.sendAway(h, s, b, from, true, move);
    }

    fn sendAway(self: *Window, h: *store_mod.Host, s: api.SessionId, b: api.BlockId, from: api.WindowId, picked: bool, then: ?Move) void {
        const owner = self.callWaiting(h, .away, "session.new_window", .{ .session_id = s, .layout = new_terminal.placeholder(new_terminal.startDir(h.factsOf(b))), .focus = false }, .pane) orelse return;
        self.away = .{ .host = h.handle, .owner = owner, .session = s, .block = b, .from = from, .picked = picked, .then = then };
    }

    fn transferTab(self: *Window, h: *store_mod.Host, s: api.SessionId, w: api.WindowId, move: Move) void {
        _ = self.callWaiting(h, .{ .transfer = .{ .move = move, .session = s, .window = w } }, "session.transfer_window", .{ .session_id = s, .window_id = w, .to_session_id = move.to.session }, .pane);
    }

    fn joinTab(self: *Window, h: *store_mod.Host, move: Move, from: api.WindowId) void {
        _ = self.callWaiting(h, .{ .join = .{ .move = move, .from = from } }, "session.move_block", .{ .session_id = move.to.session, .block_id = move.block, .anchor_block_id = move.beside, .direction = "horizontal", .side = "after" }, .pane);
    }

    fn showMoved(self: *Window, h: *store_mod.Host, s: api.SessionId, w: api.WindowId, arrival: Arrival, picked: bool) void {
        _ = h.callWith("session.focus_block", .{ .session_id = s, .block_id = arrival.block }, .none);
        self.endFollow();
        self.follow = .{ .host = h.handle, .session = s, .window = w, .arrival = arrival, .picked = picked };
    }

    fn moveNextInto(self: *Window) void {
        const m = if (self.into) |*held| held else return;
        if (m.next >= self.into_blocks.items.len) return self.endInto();
        const b = self.into_blocks.items[m.next];
        const h = self.store.host(m.host) orelse return self.endInto();
        if (h.callWith("session.move_block", .{ .session_id = m.session, .block_id = b, .anchor_block_id = m.anchor, .direction = "horizontal", .side = "after" }, .{ .reply = .{ .owner = m.owner, .act = .pane } }) == null) return self.endInto();
        m.anchor = b;
        m.next += 1;
    }

    fn endInto(self: *Window) void {
        const m = self.into orelse return;
        self.unwait(m.owner);
        self.into = null;
        if (self.cfg.config.panes.autobalance) if (m.moved_at) |revision| self.place.owe(m.session, m.window, revision);
    }

    /// Closes `t` at once, or first asks the close question when one of its
    /// panes has a reason (desk/close.zig). From a row (its x or its menu)
    /// the question opens beside that row. A remote perform never asks:
    /// nobody at the window can answer it.
    fn closeAsking(self: *Window, t: Closing, from: ?rows.Key, remote: bool) void {
        const q = (if (remote and !self.queueing) null else self.closeQuestion(t)) orelse return self.closeNow(t);
        if (self.queueing) return;
        var held = t;
        held.show = q.block;
        self.asked_close = held;
        var buf: [320]u8 = undefined;
        self.popovers.openQuestion(self.closeAnchor(t, from), .{
            .title = close.title(q.subject),
            .icon = q.icon,
            .line = close.line(&buf, q.reason),
            .button = close.button(q.subject),
            .show = q.block != null,
        }, .{ .ctx = self, .func = closeAnswered });
    }

    fn closeQuestion(self: *Window, t: Closing) ?close.Question {
        const h = self.store.host(t.host) orelse return null;
        var cover = close.covered(h.view(t.session) orelse return null, t.subject, t.window, t.block);
        var panes: std.ArrayList(close.Pane) = .empty;
        defer panes.deinit(self.alloc);
        var marked = false;
        while (cover.next()) |w| {
            close.panesOf(&panes, self.alloc, h, cover, w, &self.attention) catch return null;
            marked = marked or self.attention.unreadTab(h, w);
        }
        return close.ask(t.subject, panes.items, marked, self.cfg.config.closing.confirm, os.realNow());
    }

    /// Where the question opens: beside the row it came from, else beside
    /// the tab's or session's row while the sidebar shows it in its scrolled
    /// view, else over the pane at 0.3 of its height (a pane's own close, or
    /// the focused pane).
    fn closeAnchor(self: *Window, t: Closing, from: ?rows.Key) popover.Anchor {
        const shows = self.choices.sidebar;
        const own: ?rows.Key = switch (t.subject) {
            .tab, .other_tabs => if (rows.ofTab(self.listed, t.window.?)) |row| row.key else null,
            .session => .{ .kind = .session, .id = t.session.uuid },
            else => null,
        };
        for ([_]?rows.Key{ from, own }) |key| if (key) |k| if (self.above()) {
            if (self.bar.anchor(k)) |at| return at;
        } else if (shows) if (self.sidebar.cells.get(k)) |cells| {
            if (c.gtk_widget_get_mapped(cells.row) != 0 and self.sidebar.inView(cells.row)) return .{ .widget = cells.row, .trail = true };
        };
        const pane = t.block orelse if (self.here()) |at| at.win.focused_block_id else null;
        const root = if (pane) |b| if (self.tabs.frames.get(b)) |f| f.root else self.tabs.overlay else self.tabs.overlay;
        const width: f64 = @floatFromInt(c.gtk_widget_get_width(root));
        const height: f64 = @floatFromInt(c.gtk_widget_get_height(root));
        return .{ .widget = root, .arrow = false, .point = .{ width * 0.5, height * 0.3 } };
    }

    fn closeAnswered(ctx: *anyopaque, answer: popover.Answer) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const t = self.asked_close orelse return;
        self.asked_close = null;
        switch (answer) {
            .close => self.closeNow(t),
            // → shows the pane the line names, as a click on its Activity row
            // does, and closes nothing.
            .show => {
                const b = t.show orelse return;
                const h = self.store.host(t.host) orelse return;
                const w = (h.view(t.session) orelse return).windowOf(b) orelse return;
                self.go(.{ .tab = .{ .host = t.host, .session = t.session, .window = w.window_id orelse return, .block = b } }, true);
            },
        }
    }

    /// Closes `t`, undoably, if it is still there: a target gone since the
    /// question opened calls nothing.
    fn closeNow(self: *Window, t: Closing) void {
        const h = self.store.host(t.host) orelse return;
        if (!h.isUp() or h.view(t.session) == null) return;
        if (h.joined) |joined| if (joined.eql(t.session) and !h.viewBehind(t.session)) return self.closeJoined(h, t);
        _ = self.callWaiting(h, .{ .closing = t }, "session.attach", .{ .session_id = t.session }, close.act(t.subject));
    }

    fn closeHold(self: *const Window, h: *const store_mod.Host) rex_control.CloseHold {
        return rex_control.closeHold(h.link.api_revision, self.cfg.config.closing.time_limit.secs());
    }

    fn endSession(self: *Window, h: *store_mod.Host, session: api.SessionId, purpose: store_mod.Purpose) void {
        const hold = self.closeHold(h);
        _ = h.callWith("session.destroy", .{ .session_id = session, .undoable = hold.undoable, .undoable_for_secs = hold.undoable_for_secs }, purpose);
    }

    fn closeJoined(self: *Window, h: *store_mod.Host, t: Closing) void {
        // The covered windows as the view holds them now, not as they were asked.
        const v = h.view(t.session) orelse return;
        var cover = close.covered(v, t.subject, t.window, t.block);
        const hold = self.closeHold(h);
        if (close.ends(v, h.listedBlocks(t.session), cover)) {
            self.endSession(h, t.session, .{ .act = close.act(t.subject) });
            return self.closed_on.append(self.alloc, .{ .host = h.handle, .at_ns = self.store.now() }) catch {};
        }
        while (cover.next()) |w| switch (t.subject) {
            .tab, .other_tabs => {
                _ = h.callWith("session.close_window", .{ .session_id = t.session, .window_id = w.window_id, .undoable = hold.undoable, .undoable_for_secs = hold.undoable_for_secs }, .{ .act = close.act(t.subject) });
                self.closed_on.append(self.alloc, .{ .host = h.handle, .at_ns = self.store.now() }) catch {};
            },
            else => for (w.layerList()) |l| for (l.blockList()) |b| if (b.block_id) |id| if (cover.takes(id)) {
                self.callOwing(h, "block.close", .{ .session_id = t.session, .block_id = id, .undoable = hold.undoable, .undoable_for_secs = hold.undoable_for_secs }, t.session, .{ w.window_id, null }, false);
                self.closed_on.append(self.alloc, .{ .host = h.handle, .at_ns = self.store.now() }) catch {};
            },
        };
    }

    /// A row's close x: its tab closes, or asks first beside the row.
    fn rowClose(self: *Window, key: rows.Key) void {
        const t = switch ((rows.find(self.listed, key) orelse return).target) {
            .tab => |held| held,
            else => return,
        };
        const h = self.store.host(t.host) orelse return;
        if (!h.isUp()) return;
        self.closeAsking(.{ .host = t.host, .session = t.session, .subject = .tab, .window = t.window }, key, false);
    }

    fn rowHovered(self: *Window, key: rows.Key, inside: bool) void {
        self.showNumbers();
        self.hovered(.{ .row = key }, inside);
    }

    fn hovered(self: *Window, key: hover_mod.Key, inside: bool) void {
        const now = self.clock();
        if (inside) self.hover.enter(key, now) else self.hover.leave(now);
        self.hoverTick();
    }

    fn rowsRested(self: *Window) void {
        if (c.gtk_widget_get_visible(self.popovers.card) == 0) return;
        self.card_print = 0;
        self.hoverTick();
    }

    /// Shows the card desk/hover.zig says shows now, or none, and sets the
    /// one timeout for when to ask again. The timeout calls it; so can a
    /// test that steps its own clock.
    pub fn hoverTick(self: *Window) void {
        g.stopSource(&self.hover_source);
        const now = self.clock();
        self.hover.settle(now);
        if (self.hover.shown(now)) |key| self.openCard(key) else self.popovers.close(.card);
        if (self.hover.next()) |at| self.hover_source = c.g_timeout_add(@intCast(@max(at -| now, 1)), &hoverTimer, self);
    }

    fn hoverTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.hover_source = 0;
        self.hoverTick();
        return 0;
    }

    fn openCard(self: *Window, key: hover_mod.Key) void {
        var arena: std.heap.ArenaAllocator = .init(self.alloc);
        defer arena.deinit();
        const found = switch (key) {
            .row => |row| self.rowCard(arena.allocator(), row),
            .pane => |b| self.paneCard(arena.allocator(), b),
        } orelse return self.dismissCard();
        const print = g.fingerprint(.{ key, found.card });
        if (print == self.card_print and c.gtk_widget_get_visible(self.popovers.card) != 0) return;
        self.card_print = print;
        self.popovers.openCard(found.at, hover_card.build(found.card), self.hover.fades);
    }

    fn rowCard(self: *Window, arena: std.mem.Allocator, key: rows.Key) ?Carded {
        const row = rows.find(self.listed, key) orelse return null;
        const t = switch (row.target) {
            .tab => |held| held,
            else => return null,
        };
        const h = self.store.host(t.host) orelse return null;
        const w = (h.view(t.session) orelse return null).window(t.window) orelse return null;
        const at: popover.Anchor = if (self.above())
            .{ .widget = (self.bar.cells.get(key) orelse return null).row, .arrow = false }
        else
            .{ .widget = (self.sidebar.cells.get(key) orelse return null).row, .side = c.GTK_POS_RIGHT, .arrow = false };
        return .{ .at = at, .card = card_mod.build(arena, h, t.session, w, &self.cfg.config, os.realNow(), key.kind == .item) catch return null };
    }

    fn paneCard(self: *Window, arena: std.mem.Allocator, b: api.BlockId) ?Carded {
        const frame = self.tabs.frames.get(b) orelse return null;
        const at = self.hereOn(null) orelse return null;
        const block = at.win.block(b) orelse return null;
        const under: popover.Anchor = .{ .widget = frame.header.title_pill, .side = c.GTK_POS_BOTTOM, .arrow = false, .gap = card_gap };
        return .{ .at = under, .card = card_mod.buildPane(arena, at.h, block, &self.cfg.config, os.realNow()) catch return null };
    }

    fn dismissCard(self: *Window) void {
        self.hover.dismiss();
        g.stopSource(&self.hover_source);
        self.popovers.close(.card);
    }

    fn pressOrScrollDismissesCard(_: *c.GtkEventControllerLegacy, event: *c.GdkEvent, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        switch (c.gdk_event_get_event_type(event)) {
            c.GDK_BUTTON_PRESS, c.GDK_TOUCH_BEGIN, c.GDK_SCROLL => self.dismissCard(),
            else => {},
        }
        return 0;
    }

    fn direction(action: actions.Action) layout.Direction {
        return switch (action) {
            .split_left, .focus_left, .move_left => .left,
            .split_right, .focus_right, .move_right => .right,
            .split_up, .focus_up, .move_up => .up,
            else => .down,
        };
    }

    /// rex aims focus moves at its active window: make it the shown tab
    /// first when another client moved it.
    fn activate(at: Here) void {
        if (at.v.active_window_id) |active| if (active.eql(at.w)) return;
        _ = at.h.callWith("session.focus_window", .{ .session_id = at.s, .window_id = at.w }, .none);
    }

    fn showWindow(self: *Window, at: Here, w: ?api.WindowId, picked: bool) void {
        const id = w orelse return;
        ask(at.h, self.showTabBy(at.h, at.s, id, picked));
        self.refresh();
    }

    /// Navigate Back asks rex to step back through the shown host's focus
    /// history, and shows where it lands; Forward returns to where a Back
    /// started. A repeat of Back waits for the cursor of the one before.
    fn navigate(self: *Window, back: bool, picked: bool) void {
        const h = self.shownHost() orelse return;
        if (!h.isUp()) return;
        if (self.history_on != h.handle) {
            self.history.moved();
            self.history_on = h.handle;
        }
        if (self.follow) |f| if ((f.nav == .back and f.owner != null) or (!picked and f.until_ns > 0)) return;
        self.endFollow();
        if (back) {
            const at = self.here();
            const b = if (at) |held| held.win.focused_block_id else null;
            const from: ?history.Stop = if (b) |id| .{ .session = at.?.s, .window = at.?.w, .block = id } else null;
            const owner = self.callWaiting(h, .follow, "focus_history.reverse", .{ .cursor = self.history.cursor }, null) orelse return;
            self.follow = .{ .host = h.handle, .owner = owner, .nav = .back, .from = from, .picked = picked };
            return;
        }
        const stop = self.history.takeForward() orelse return;
        self.follow = .{ .host = h.handle, .session = stop.session, .window = stop.window, .nav = .forward, .picked = picked };
        self.refresh();
    }

    /// Forward's focus_block, once its session is attached.
    fn settleForward(self: *Window) void {
        const h = self.store.host(self.history_on orelse return) orelse return;
        const stop = self.history.land(h.joined) orelse return;
        _ = h.callWith("session.focus_block", .{ .session_id = stop.session, .block_id = stop.block }, .none);
    }

    fn callFollow(self: *Window, h: *store_mod.Host, method: []const u8, args: anytype, session: ?api.SessionId, act: failure.Act, picked: bool) void {
        const owner = self.callWaiting(h, .follow, method, args, act) orelse return;
        if (self.follow) |f| if (!picked and f.until_ns > 0) return;
        self.followOn(h, owner, session, picked, picked and act != .tab_move);
    }

    fn followOn(self: *Window, h: *store_mod.Host, owner: store_mod.Owner, session: ?api.SessionId, picked: bool, takes: bool) void {
        self.ahead.end(self);
        self.follow = .{ .host = h.handle, .owner = owner, .session = session, .picked = picked, .open = takes, .until_ns = if (takes) self.store.now() + typeahead.limit_ns else 0 };
    }

    fn undoNext(self: *Window, asked: bool) void {
        const h = close.takeUndoHost(&self.closed_on, self.undo.pressed_ns, self.store) orelse {
            if (asked) for (self.store.hosts.items) |h| if (h.awaits("client.undo_close")) return;
            return if (asked and self.closed_on.items.len == 0) self.toasts.show(failure.undo_end) else c.gtk_widget_error_bell(self.window);
        };
        if (asked and self.follow != null) _ = h.callWith("client.undo_close", api.NoArgs{}, .{ .act = .undo_close }) else self.callFollow(h, "client.undo_close", api.NoArgs{}, null, .undo_close, self.undo.picked);
    }

    fn endFollow(self: *Window) void {
        if (!self.ahead.waits()) self.follow = null;
        if (self.follow) |*f| f.left = true;
    }

    fn followAnswered(self: *Window, o: store_mod.Outcome) void {
        var f = self.follow orelse return;
        if (f.owner != o.owner) return;
        self.follow = null;
        self.store.changed();
        if (!o.ok()) return;
        const answer = api.parse(typeahead.Answer, self.arena.allocator(), o.text()) catch typeahead.Answer{};
        if (f.nav == .back) self.history.backed(f.from, answer.reversed, answer.cursor);
        const made = answer.made();
        if (f.until_ns > 0) f.block = made.block;
        f.revision = if (f.window == null) made.revision else answer.to_revision;
        if (answer.session_id) |s| f.session = s;
        if (answer.window_id) |tab| f.window = tab;
        f.owner = null;
        self.follow = f;
    }

    /// Starts a wait: the owner its replies come to, or null when it can't
    /// be held.
    fn wait(self: *Window, w: Wait) ?store_mod.Owner {
        const owner = self.store.open();
        self.waits.put(self.alloc, owner, w) catch {
            self.store.close(owner);
            return null;
        };
        return owner;
    }

    /// Sends a call whose replies come to a new wait, for the person's act
    /// when `act` names one: the wait's owner, or null, with no wait left
    /// open, when it couldn't be held or sent.
    fn callWaiting(self: *Window, h: *store_mod.Host, w: Wait, method: []const u8, args: anytype, act: ?failure.Act) ?store_mod.Owner {
        const owner = self.wait(w) orelse return null;
        if (h.callWith(method, args, .{ .reply = .{ .owner = owner, .act = act } }) != null) return owner;
        self.unwait(owner);
        return null;
    }

    fn unwait(self: *Window, owner: store_mod.Owner) void {
        const held = self.waits.fetchSwapRemove(owner) orelse return;
        if (held.value == .action) held.value.action.deinit(self.alloc);
        self.store.close(owner);
    }

    /// Ends the waits of one kind: a new Reload Config or take replaces the
    /// last one's.
    fn endWaits(self: *Window, kind: std.meta.Tag(Wait)) void {
        var i = self.waits.count();
        while (i > 0) {
            i -= 1;
            if (std.meta.activeTag(self.waits.values()[i]) == kind) self.unwait(self.waits.keys()[i]);
        }
    }

    /// How many waits of one kind are open; the window tests read it.
    pub fn waiting(self: *const Window, kind: std.meta.Tag(Wait)) usize {
        var n: usize = 0;
        for (self.waits.values()) |w| n += @intFromBool(std.meta.activeTag(w) == kind);
        return n;
    }

    fn readOutcomes(self: *Window) void {
        var place_moves = false;
        for (self.store.hosts.items) |h| if (self.readOutcomesOf(h)) {
            place_moves = true;
        };
        if (place_moves) self.refresh();
    }

    /// Takes the host's outcomes whole, then hands each to its wait while
    /// that is open: a handler may end a wait or start one as it reads.
    /// Whether the place moves.
    fn readOutcomesOf(self: *Window, h: *store_mod.Host) bool {
        var taken = h.outcomes;
        h.outcomes = .empty;
        defer {
            for (taken.items) |o| o.deinit(self.store.alloc);
            taken.deinit(self.store.alloc);
        }
        var place_moves = false;
        for (taken.items) |o| if (self.waits.get(o.owner)) |w| {
            if (self.readOutcome(h, o, w) == .place_moves) place_moves = true;
        } else self.audio.lines.outcome(h, o);
        return place_moves;
    }

    fn readOutcome(self: *Window, h: *store_mod.Host, o: store_mod.Outcome, w: Wait) enum { place_stays, place_moves } {
        self.followAnswered(o);
        if (o.result == .lost or (w == .closing and o.ok() and !h.isUp())) {
            self.replyLost(o, w);
            return .place_stays;
        }
        switch (w) {
            .reload => {
                self.unwait(o.owner);
                self.reloadAnswered(h, o);
            },
            .restart, .follow => self.unwait(o.owner),
            .take => {
                self.unwait(o.owner);
                self.claim.settled();
            },
            .dropped => |d| {
                self.unwait(o.owner);
                const rev = if (o.ok()) api.parse(api.Revision, self.arena.allocator(), o.text()) catch null else null;
                if (rev) |r| self.place.owe(d.session, d.window, r.revision);
                self.dropAnswered(d.block, if (rev) |r| r.revision else null);
            },
            .hover => |b| {
                self.unwait(o.owner);
                const rev = if (o.ok()) api.parse(api.Revision, self.arena.allocator(), o.text()) catch null else null;
                pointer.Asked.answered(&self.asked, b, if (rev) |r| r.revision else null);
                // A view that reached the answer first shows its focus now.
                if (self.asked) |a| if (h.view(a.session)) |v| pointer.Asked.seen(&self.asked, a.session, v.revision);
            },
            .closing => |t| {
                self.unwait(o.owner);
                if (!o.ok()) return .place_stays;
                self.store.putAttached(h, t.session, o.text()) catch return .place_stays;
                self.closeJoined(h, t);
            },
            .action => |call| {
                defer self.unwait(o.owner);
                if (o.ok()) self.queued(h, o.text()) else self.actionFailed(call.session, call.title, o.text());
            },
            .into => {
                const m = if (self.into) |*held| held else return .place_stays;
                if (!o.ok()) {
                    self.endInto();
                    return .place_moves;
                }
                if (m.next > 0) if (api.parse(api.Revision, self.arena.allocator(), o.text())) |moved| {
                    m.moved_at = moved.revision;
                } else |_| {};
                self.moveNextInto();
                return .place_moves;
            },
            .owing => |owing| {
                self.unwait(o.owner);
                if (o.ok()) self.owe(owing.session, owing.windows, o.text());
                return .place_moves;
            },
            .transfer => |t| {
                self.unwait(o.owner);
                if (o.ok()) self.joinTab(h, t.move, t.window) else self.showMoved(h, t.session, t.window, .{ .block = t.move.block, .alone = true }, true);
                return .place_moves;
            },
            .join => |join| {
                self.unwait(o.owner);
                const to = join.move.to;
                if (!o.ok()) {
                    self.showMoved(h, to.session, join.from, .{ .block = join.move.block }, true);
                    return .place_moves;
                }
                if (self.cfg.config.panes.autobalance) self.owe(to.session, .{ to.window, join.from }, o.text());
                self.showMoved(h, to.session, to.window, .{ .block = join.move.block }, true);
                return .place_moves;
            },
            .sized => |b| self.sizeAnswered(o.owner, b, if (o.ok()) .ok else .failed),
            .resized => |call| {
                self.unwait(o.owner);
                const rev = if (o.ok()) api.parse(api.Revision, self.arena.allocator(), o.text()) catch null else null;
                self.tabs.resizeAnswered(call, if (rev) |r| r.revision else null);
                if (rev) |r| self.place.owe(call.session, null, r.revision);
                return .place_moves;
            },
            .download => for (self.downloads.items, 0..) |d, i| if (d.owner) |held| if (held == o.owner) {
                self.downloadAnswered(i, o);
                break;
            },
            .upload => for (self.uploads.items, 0..) |u, i| if (u.owner == o.owner) {
                switch (u.job) {
                    .asking, .placing => self.copyAnswered(i, o),
                    .sending => |batch| {
                        var buf: [512]u8 = undefined;
                        var fba = std.heap.FixedBufferAllocator.init(&buf);
                        const T = struct { ticket: []const u8 = "" };
                        const t = if (!o.ok()) T{} else std.json.parseFromSliceLeaky(T, fba.allocator(), o.text(), .{ .ignore_unknown_fields = true }) catch T{};
                        batch.give(rex_data.decodeTicket(t.ticket) catch null, if (o.ok()) "" else o.text());
                    },
                }
                break;
            },
            .lift => |b| {
                self.unwait(o.owner);
                if (o.ok()) self.liftAnswered(h, b, o.text());
            },
            .clip_read => if (self.clip_read) |*r| self.clipPage(r, o),
            .insert_path => if (self.insert_path) |view| view.answered(o),
            .directory => self.folderListed(o),
            .preview => |p| {
                self.previewAnswered(h, o, p);
                return .place_moves;
            },
            .away => if (self.away) |*m| {
                if (self.awayAnswered(m, o)) return .place_moves;
            },
        }
        return .place_stays;
    }

    fn replyLost(self: *Window, o: store_mod.Outcome, w: Wait) void {
        switch (w) {
            .reload, .action, .follow, .owing, .transfer, .join, .preview, .restart, .lift => self.unwait(o.owner),
            .take => {
                self.unwait(o.owner);
                self.claim.settled();
            },
            .dropped => |d| {
                self.unwait(o.owner);
                self.dropAnswered(d.block, null);
            },
            .hover => |b| {
                self.unwait(o.owner);
                pointer.Asked.answered(&self.asked, b, null);
            },
            .sized => |b| self.sizeAnswered(o.owner, b, .failed),
            .resized => |call| {
                self.unwait(o.owner);
                self.tabs.resizeAnswered(call, null);
            },
            .closing => |t| {
                self.unwait(o.owner);
                self.toasts.show(failure.toast(self.arena.allocator(), close.act(t.subject), "", transfers.host_dropped) catch return);
            },
            .into => self.endInto(),
            .away => self.endAway(),
            .clip_read => self.endClipRead(),
            .insert_path => if (self.insert_path) |view| view.answered(o),
            .directory => self.dropFolder(),
            .download => for (self.downloads.items, 0..) |d, i| if (d.owner) |held| if (held == o.owner) {
                self.endDownload(i, null);
                break;
            },
            .upload => for (self.uploads.items, 0..) |u, i| if (u.owner == o.owner) {
                switch (u.job) {
                    .asking, .placing => {
                        var tb: [600]u8 = undefined;
                        self.endUpload(i, .{ .failed = transfers.copyFailed(u.serial, u.job.first(), transfers.host_dropped, &tb) });
                    },
                    .sending => |batch| batch.give(null, transfers.uploadFailure(.host_canceled)),
                }
                break;
            },
        }
    }

    /// A call made for the person's act, or a key, failed: Rex.app's
    /// sentence over rex's message.
    fn showFailures(self: *Window) void {
        for (self.store.hosts.items) |h| {
            for (h.failures.items) |f| {
                defer self.store.alloc.free(f.message);
                const act = switch (f.of) {
                    .key => |k| {
                        self.keyFailed(h, k, f.message);
                        continue;
                    },
                    .act => |act| if (act == .paste and f.code != .too_large) .pane else act,
                };
                if (act == .server_stop) self.restarting = false;
                if (act == .undo_close and f.code == .not_found) {
                    close.undoSpent(&self.closed_on, h.handle, f.sent_ns);
                    self.undoNext(true);
                    continue;
                }
                const session = if (self.place.session) |s| if (h.session(s)) |held| held.label else "" else "";
                var arena = std.heap.ArenaAllocator.init(self.alloc);
                defer arena.deinit();
                self.toasts.show(failure.toast(arena.allocator(), act, session, f.message) catch continue);
            }
            h.failures.clearRetainingCapacity();
        }
    }

    /// "Action failed", naming the session and what failed, with rex's
    /// message.
    fn actionFailed(self: *Window, session: []const u8, title: []const u8, message: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        self.toasts.show(notice.failed(arena.allocator(), session, title, message) catch return);
    }

    fn keyFailed(self: *Window, h: *store_mod.Host, k: store_mod.KeyCall, message: []const u8) void {
        const session = if (h.session(k.session)) |s| s.label else "";
        self.actionFailed(session, k.label(), message);
    }

    fn blockOf(h: *const store_mod.Host, s: api.SessionId, b: api.BlockId) ?*const api.Block {
        const v = h.view(s) orelse return null;
        return (v.windowOf(b) orelse return null).block(b);
    }

    fn ownerOf(h: *const store_mod.Host, s: api.SessionId, b: api.BlockId) ?api.ClientId {
        return (blockOf(h, s, b) orelse return null).owner;
    }

    fn take(self: *Window, b: api.BlockId) void {
        const h = self.tabsHost() orelse return;
        const s = self.place.session orelse return;
        const me = h.client_id orelse return;
        if (!self.claim.wants(b, ownerOf(h, s, b), me)) return;
        // A take replaces the last: its answer no longer settles the claim.
        self.endWaits(.take);
        _ = self.callWaiting(h, .take, "session.own_block", .{ .session_id = s, .block_ids = &[_]api.BlockId{b}, .mode = @tagName(claim_mod.Mode.take) }, null) orelse return self.claim.settled();
        self.claim.sent(b, me);
        log.line(h.who(), "take", "session={f} block={f} owner={?f} active={}", .{ s, b, ownerOf(h, s, b), self.claim.active });
    }

    fn payOwed(self: *Window) void {
        if (!self.claim.owed) return;
        const b = self.tabs.focused orelse return;
        const h = self.tabsHost() orelse return;
        if (!h.isUp() or h.client_id == null) return;
        self.claim.owed = false;
        self.take(b);
    }

    fn activeChanged(self: *Window) void {
        const active = c.gtk_window_is_active(@ptrCast(self.window)) != 0;
        log.line(.main, "desk-window", "active={}", .{active});
        self.claim.activation(active);
        // A key let go in another window never reaches this one.
        if (!active) {
            self.consumed = .empty;
            self.passed = .empty;
            self.swallowed = null;
            self.presses.cancel();
            _ = self.tabs.cancelCarry();
        }
        if (self.claim.active) self.claim.next_activation = .person;
        self.payOwed();
        self.refresh();
    }

    fn settleDrops(self: *Window) void {
        for (self.store.hosts.items) |h| if (!h.isUp()) while (self.asks.of(h.handle)) |held_ask| self.tabs.askClipboard(held_ask.block, false);
    }

    fn readRaised(self: *Window) void {
        const a = self.store.alloc;
        for (self.store.hosts.items) |h| {
            var taken = h.raised;
            h.raised = .empty;
            defer taken.deinit(a);
            for (taken.items) |r| {
                if (std.mem.eql(u8, r.type, "block_event")) {
                    self.blockRaised(h, r.payload);
                } else if (std.mem.eql(u8, r.type, "client_prompt_requested")) {
                    self.promptRequested(h, r.payload);
                } else if (std.mem.eql(u8, r.type, "client_prompt_ended")) {
                    self.promptEnded(h, r.payload);
                } else if (std.mem.eql(u8, r.type, "client_perform_requested")) {
                    self.performRequested(h, r.payload);
                }
                a.free(r.type);
                a.free(r.payload);
            }
        }
    }

    fn blockRaised(self: *Window, h: *store_mod.Host, payload: []const u8) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const E = struct { session_id: api.SessionId, block_id: api.BlockId, name: []const u8, payload: std.json.Value = .null };
        const e = api.parse(E, a, payload) catch return;
        if (std.mem.eql(u8, e.name, "desktop_notification")) return self.programNotified(h, e.block_id, e.payload);
        if (std.mem.eql(u8, e.name, "ports_changed")) return self.portsChanged(h, e.block_id, e.payload);
        if (!std.mem.eql(u8, e.name, "clipboard_written")) return;
        if (!self.place.isShown(h.key, e.session_id)) return;
        const me = h.client_id orelse return;
        const owner = ownerOf(h, e.session_id, e.block_id) orelse return;
        if (!owner.eql(me)) return;
        const copy = api.parseValue(struct { text: ?[]const u8 = null, id: u64 = 0, bytes: u64 = 0 }, a, e.payload) catch return;
        self.endClipRead();
        if (copy.text) |t| return self.setClipboard(t);
        if (copy.bytes == 0 or copy.bytes > max_copy_bytes) return;
        var method: [128]u8 = undefined;
        const reader = self.callWaiting(h, .clip_read, h.screenMethod(&method, "clipboard_read", e.session_id, e.block_id) orelse return, .{ .session_id = e.session_id, .block_id = e.block_id, .args = .{ .id = copy.id, .offset = 0, .max_bytes = page_bytes } }, null) orelse return;
        self.clip_read = .{ .to = .{ .host = h.handle, .session = e.session_id, .block = e.block_id }, .id = copy.id, .owner = reader };
    }

    fn clipPage(self: *Window, r: *ClipRead, o: store_mod.Outcome) void {
        if (!o.ok()) return self.endClipRead();
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const p = std.json.parseFromSliceLeaky(struct { data: []const u8 = "", eof: bool = true }, arena.allocator(), o.text(), .{ .ignore_unknown_fields = true }) catch return self.endClipRead();
        if (r.text.items.len + p.data.len > max_copy_bytes) return self.endClipRead();
        r.text.appendSlice(self.alloc, p.data) catch return self.endClipRead();
        if (p.eof) {
            self.setClipboard(r.text.items);
            return self.endClipRead();
        }
        const h = self.store.host(r.to.host) orelse return self.endClipRead();
        if (h.screenCall("clipboard_read", r.to.session, r.to.block, .{ .id = r.id, .offset = r.text.items.len, .max_bytes = page_bytes }, .{ .reply = .{ .owner = r.owner } }) == null) self.endClipRead();
    }

    fn endClipRead(self: *Window) void {
        if (self.clip_read) |*r| {
            r.text.deinit(self.alloc);
            self.unwait(r.owner);
        }
        self.clip_read = null;
    }

    fn setClipboard(self: *Window, text: []const u8) void {
        self.putText(c.gtk_widget_get_clipboard(self.window).?, text);
    }

    fn putText(self: *Window, clipboard: *c.GdkClipboard, text: []const u8) void {
        const z = self.alloc.dupeSentinel(u8, text, 0) catch return;
        defer self.alloc.free(z);
        c.gdk_clipboard_set_text(clipboard, z.ptr);
    }

    fn clipAsked(self: *Window, h: *store_mod.Host, s: api.SessionId, b: api.BlockId, q: clipboard_query.Terminator) void {
        const me = h.client_id orelse return;
        if (ownerOf(h, s, b)) |o| if (!o.eql(me)) return;
        self.asks.open(self.alloc, h.handle, s, b, q, os.now()) catch return;
        self.tabs.askClipboard(b, true);
        self.armAskTimer();
    }

    fn armAskTimer(self: *Window) void {
        g.stopSource(&self.ask_timer);
        const at = self.asks.nextDeadline() orelse return;
        self.ask_timer = c.g_timeout_add(@intCast(@max(at - os.now(), 0) + 100), &askTimer, self);
    }

    fn askTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.ask_timer = 0;
        while (self.asks.expired(os.now())) |held_ask| answerAsk(self, held_ask, "");
        self.armAskTimer();
        return 0;
    }

    fn settleAsks(self: *Window) void {
        var i = self.asks.list.items.len;
        while (i > 0) {
            i -= 1;
            const held_ask = self.asks.list.items[i];
            const h = self.store.host(held_ask.host) orelse {
                _ = self.asks.list.orderedRemove(i);
                self.answerAsk(held_ask, "");
                continue;
            };
            const other = if (ownerOf(h, held_ask.session, held_ask.block)) |o| !o.eql(h.client_id orelse o) else false;
            if (self.place.isShown(h.key, held_ask.session) and !other) {
                if (!held_ask.allowed) self.tabs.askClipboard(held_ask.block, true);
                continue;
            }
            _ = self.asks.list.orderedRemove(i);
            self.answerAsk(held_ask, "");
        }
    }

    fn answerAsk(self: *Window, held_ask: Asks.Ask, text: []const u8) void {
        self.tabs.askClipboard(held_ask.block, false);
        const h = self.store.host(held_ask.host) orelse return;
        const reply = clipboard_query.reply(self.alloc, text, held_ask.terminator) catch return;
        defer self.alloc.free(reply);
        var rest: []const u8 = reply;
        while (rest.len > 0) {
            const n = @min(rest.len, keys.max_input_bytes);
            _ = h.screenCall("write", held_ask.session, held_ask.block, .{ .data = rest[0..n] }, .none);
            rest = rest[n..];
        }
    }

    fn clipAnswered(ctx: *anyopaque, b: api.BlockId, allow: bool) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (!allow) return self.answerAsk(self.asks.take(b) orelse return, "");
        if (!self.asks.allow(b)) return;
        self.tabs.askClipboard(b, false);
        self.take(b);
        const r = self.alloc.create(ClipAnswer) catch return self.answerAsk(self.asks.take(b).?, "");
        r.* = .{ .window = self, .alloc = self.alloc, .block = b };
        c.gdk_clipboard_read_text_async(c.gtk_widget_get_clipboard(self.window), self.launches, &clipText, r);
    }

    fn clipText(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const r: *ClipAnswer = @ptrCast(@alignCast(data));
        const self, const block = .{ r.window, r.block };
        r.alloc.destroy(r);
        var err: ?*c.GError = null;
        const text = c.gdk_clipboard_read_text_finish(@ptrCast(source), res, &err);
        defer if (text != null) c.g_free(text);
        defer if (err) |e| c.g_error_free(e);
        // Cancelled when the window went: its asks went with it.
        if (c.g_error_matches(err, c.g_io_error_quark(), c.G_IO_ERROR_CANCELLED) != 0) return;
        self.answerAsk(self.asks.takeAllowed(block) orelse return, if (text != null) std.mem.span(text) else "");
    }

    fn observeStatus(self: *Window) void {
        var rises: std.ArrayList(status.Key) = .empty;
        defer rises.deinit(self.alloc);
        self.attention.observe(self.alloc, self.store, &rises) catch return;
        const front = if (self.windowActive()) self.hereOn(null) else null;
        if (self.windowActive() or !self.toplevelFocused()) self.attention.look(self.alloc, if (front) |f| .{ .host = f.h, .window = f.win } else null) catch return;
        for (rises.items) |key| self.postRise(key);
        var it = self.posted.keyIterator();
        while (it.next()) |key| {
            if (self.store.hostByKey(key.host)) |h| if (h.conn != .paused and self.attention.unseen.contains(key.*)) continue;
            var ib: [64]u8 = undefined;
            desktop_notification.withdraw(self.app, notify.id(&ib, key.block));
            self.posted.removeByPtr(key);
            it = self.posted.keyIterator();
        }
        self.setBadge(self.attention.badge(self.store, &self.cfg.config.notifications));
        self.collapsed.prune(self.store);
    }

    /// The person typed in a block: it is seen, and its tab no longer unread.
    fn typedIn(self: *Window, h: *store_mod.Host, b: api.BlockId) void {
        if (!self.attention.typed(h, b)) return;
        self.refresh();
    }

    /// Whether a notification from this block posts now: notify.posts, asked
    /// with GTK's word on whether the window is in front, then the throttle.
    fn mayPost(self: *Window, from: notify.From, h: *store_mod.Host, w: *const api.Window, b: api.BlockId) bool {
        if (!notify.posts(&self.cfg.config.notifications, from, self.windowActive(), self.attention.isMuted(h, w))) return false;
        return self.throttleAllows(h, b);
    }

    fn windowActive(self: *const Window) bool {
        return c.gtk_window_is_active(@ptrCast(self.window)) != 0;
    }

    fn toplevelFocused(self: *const Window) bool {
        const surface = c.gtk_native_get_surface(@ptrCast(self.window)) orelse return false;
        return c.gdk_toplevel_get_state(@ptrCast(surface)) & c.GDK_TOPLEVEL_STATE_FOCUSED != 0;
    }

    /// The one rate limit on a block's side effects, asked once for all of them.
    fn throttleAllows(self: *Window, h: *store_mod.Host, b: api.BlockId) bool {
        return self.throttle.allow(self.alloc, .{ .host = h.key orelse return false, .block = b }, os.monotonicMs(), self.cfg.config.notifications.throttle_ms) catch false;
    }

    fn postRise(self: *Window, key: status.Key) void {
        const h = self.store.hostByKey(key.host) orelse return;
        const s = h.sessionOf(key.block) orelse return;
        const w = (h.view(s) orelse return).windowOf(key.block) orelse return;
        const facts = h.factsOf(key.block) orelse return;
        const summary = status.summary(facts);
        // A rise may post a notification, play a sound, or both: each is
        // decided on its own, and the throttle is asked once.
        const n = &self.cfg.config.notifications;
        const muted = self.attention.isMuted(h, w);
        const posts = notify.posts(n, .{ .rise = summary }, self.windowActive(), muted);
        const cue = notify.sound(n, summary, muted);
        if (!posts and cue == null) return;
        if (!self.throttleAllows(h, key.block)) return;
        if (cue) |name| sound.play(name, n.volume);
        if (!posts) return;
        var tb: title_mod.Buf = undefined;
        var buf: notify.Buf = undefined;
        const tab = title_mod.tab(w, if (w.focused_block_id) |f| h.factsOf(f) else null, self.cfg.config.titles.prefer_generated, &tb);
        self.post(h, key.block, notify.rise(&buf, summary, status.record(facts), if (h.session(s)) |held| held.label else "", tab));
        self.posted.put(self.alloc, key, {}) catch {};
    }

    fn programNotified(self: *Window, h: *store_mod.Host, b: api.BlockId, payload: std.json.Value) void {
        const s = h.sessionOf(b) orelse return;
        const w = (h.view(s) orelse return).windowOf(b) orelse return;
        if (!self.mayPost(.program, h, w, b)) return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const p = api.parseValue(struct { title: []const u8 = "", body: []const u8 = "" }, arena.allocator(), payload) catch return;
        var tb: title_mod.Buf = undefined;
        var buf: notify.Buf = undefined;
        const tab = title_mod.tab(w, if (w.focused_block_id) |f| h.factsOf(f) else null, self.cfg.config.titles.prefer_generated, &tb);
        self.post(h, b, notify.program(&buf, p.title, p.body, if (h.session(s)) |held| held.label else "", tab));
    }

    fn post(self: *Window, h: *store_mod.Host, b: api.BlockId, t: notify.Text) void {
        var ib: [64]u8 = undefined;
        var tg: [320]u8 = undefined;
        desktop_notification.post(self.app, notify.id(&ib, b), t.title, t.body, notify.target(&tg, h, b) orelse return);
    }

    fn notificationClicked(ctx: ?*anyopaque, text: []const u8) void {
        const self: *Window = @ptrCast(@alignCast(ctx.?));
        const t = notify.clicked(self.store, text) orelse return;
        self.awaited = null;
        c.gtk_window_present(@ptrCast(self.window));
        if (!self.palette.opts.sticky) self.palette.close();
        self.showBlock(t.host, t.block);
    }

    fn showBlock(self: *Window, h: *store_mod.Host, b: api.BlockId) void {
        const s = h.sessionOf(b) orelse return;
        const w = ((h.view(s) orelse return).windowOf(b) orelse return).window_id orelse return;
        self.go(.{ .tab = .{ .host = h.handle, .session = s, .window = w, .block = b } }, true);
    }

    fn sidebarMode(self: *Window, activity: bool) void {
        self.choices.set(.mode, if (activity) .activity else .tabs);
        if (activity and self.ages_source == 0) self.ages_source = c.g_timeout_add_seconds(30, &agesTick, self);
        if (!activity) g.stopSource(&self.ages_source);
        self.refresh();
    }

    fn agesTick(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.refresh();
        return 1;
    }

    /// Shows Activity or the tabs list through the Activity button, so the
    /// button and the list never disagree; a change of grouping alone is
    /// saved and shown here. Showing Activity reveals a hidden sidebar.
    fn showActivity(self: *Window, on: bool) void {
        if (on and !self.choices.sidebar) self.toggleSidebar();
        const button: *c.GtkToggleButton = @ptrCast(self.sidebar.activity);
        if ((c.gtk_toggle_button_get_active(button) != 0) != on) return c.gtk_toggle_button_set_active(button, @intFromBool(on));
        self.refresh();
    }

    pub fn setBadge(self: *Window, n: usize) void {
        if (n == self.badge) return;
        self.badge = n;
        var buf: [32]u8 = undefined;
        const text: [:0]const u8 = if (n > 0) std.fmt.bufPrintSentinel(&buf, "({d}) nom", .{n}, 0) catch "nom" else "nom";
        c.gtk_window_set_title(@ptrCast(self.window), text.ptr);
        self.sidebar.setBadge(n);
        g.setVisible(self.bar.eye_dot, n > 0);
        self.settleToggle();
    }

    /// A paste's, a drop's or a chooser's read arrives: given to its pane
    /// while the tab area still shows it on the host its key names. A host
    /// that went while the read was out is named by no key, though another
    /// may since have been made where it was.
    fn arrived(ctx: *anyopaque, to: upload_paste.Key, got: upload_paste.Got) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (to.ahead != null and !self.ahead.reading) return upload_paste.free(self.alloc, got);
        const h = self.store.host(to.host) orelse return upload_paste.free(self.alloc, got);
        const shown = self.tabs.host == h.handle and self.tabs.frames.get(to.block) != null;
        const s = to.ahead orelse (if (shown) h.sessionOf(to.block) else null) orelse return upload_paste.free(self.alloc, got);
        self.give(.{ .host = h.handle, .session = s, .block = to.block }, got);
        if (to.ahead == null) return;
        self.ahead.reading = false;
        self.settleFollow();
    }

    /// What a paste, a drop or a chooser brought for a pane; refused with the
    /// bell while its host isn't up, as a key is.
    fn give(self: *Window, to: Target, got: upload_paste.Got) void {
        const h = self.store.host(to.host) orelse return upload_paste.free(self.alloc, got);
        const way = drops.wayOf(h, to.session, to.block);
        if (!h.isUp() or (got != .text and way == .none)) {
            c.gtk_widget_error_bell(self.window);
            return upload_paste.free(self.alloc, got);
        }
        if (got == .files or got == .text) {
            self.typedIn(h, to.block);
            self.followLive(to.block);
        }
        switch (got) {
            .files => |files| if (way == .drop) self.startDrop(h, to, files) else self.startUpload(h, to, files),
            .text => |text| {
                defer self.alloc.free(text);
                _ = h.callWith("block.event", .{ .session_id = to.session, .block_id = to.block, .event = .{ .type = "paste", .payload = .{ .text = text } } }, .{ .act = .paste });
            },
            .refused => |r| self.refuseUpload(r),
            .nothing => c.gtk_widget_error_bell(self.window),
        }
    }

    const Inserting = struct { win: *Window, to: upload_paste.Key };

    /// Insert File… and Insert Photo…: the system's chooser, whose files go
    /// to the pane as a drop's do.
    fn insertFiles(self: *Window, to: upload_paste.Key, photo: bool) void {
        const pick = self.alloc.create(Inserting) catch return;
        pick.* = .{ .win = self, .to = to };
        const dialog = c.gtk_file_dialog_new();
        defer g.unref(dialog);
        c.gtk_file_dialog_set_title(dialog, if (photo) "Insert Photo" else "Insert File");
        c.gtk_file_dialog_set_accept_label(dialog, "Insert");
        if (photo) {
            const images = c.gtk_file_filter_new();
            defer g.unref(images);
            c.gtk_file_filter_set_name(images, "Images");
            c.gtk_file_filter_add_mime_type(images, "image/*");
            const store = c.g_list_store_new(c.gtk_file_filter_get_type());
            defer g.unref(store);
            c.g_list_store_append(store, images);
            c.gtk_file_dialog_set_filters(dialog, @ptrCast(store));
            c.gtk_file_dialog_set_default_filter(dialog, images);
        }
        c.gtk_file_dialog_open_multiple(dialog, @ptrCast(self.window), self.launches, &inserted, pick);
    }

    fn inserted(source: [*c]c.GObject, res: ?*c.GAsyncResult, data: ?*anyopaque) callconv(.c) void {
        const pick: *Inserting = @ptrCast(@alignCast(data));
        const self = pick.win;
        defer self.alloc.destroy(pick);
        const model = c.gtk_file_dialog_open_multiple_finish(@ptrCast(source), res, null) orelse return;
        defer g.unref(model);
        upload_paste.filesOfModel(self.alloc, model, pick.to, self.launches, .{ .ctx = self, .func = arrived });
    }

    fn termLift(ctx: *anyopaque, w: *TerminalWidget, at: pointer.Place) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.tabsHost() orelse return;
        const held = h.heldBlock(w.pane.session, w.pane.block) orelse return;
        if (!held.drag) return;
        self.endWaits(.lift);
        var method_buf: [128]u8 = undefined;
        const method = h.screenMethod(&method_buf, "drag", w.pane.session, w.pane.block) orelse return;
        _ = self.callWaiting(h, .{ .lift = w.pane.block }, method, .{ .session_id = w.pane.session, .block_id = w.pane.block, .args = .{ .at = .{ .x = at.x, .y = at.y } } }, null);
    }

    fn liftAnswered(self: *Window, h: *store_mod.Host, b: api.BlockId, answer: []const u8) void {
        const w = (self.tabs.frames.get(b) orelse return).term orelse return;
        const arena = self.arena.allocator();
        const lifted = (drops.lifted(arena, h, w.pane.session, b, answer) catch return) orelse return;
        w.giveLift(Lift.create(arena, lifted, h) catch return);
    }

    fn termTakes(ctx: *anyopaque, w: *TerminalWidget, lifted: ?[]const u8) bool {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.tabsHost() orelse return false;
        const text = lifted orelse return drops.takes(h, w.pane.session, w.pane.block);
        const from_pane = api.parse(drops.Lifted, self.arena.allocator(), text) catch return false;
        return from_pane.landsOn(h, w.pane.session, w.pane.block);
    }

    fn termDropped(ctx: *anyopaque, w: *TerminalWidget, value: *const c.GValue) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.tabsHost() orelse return;
        if (g.bytesOf(value)) |text| {
            const lifted = api.parse(drops.Lifted, self.arena.allocator(), text) catch return;
            if (!lifted.landsOn(h, w.pane.session, w.pane.block)) return c.gtk_widget_error_bell(self.window);
            self.placeLifted(h, .{ .host = h.handle, .session = w.pane.session, .block = w.pane.block }, lifted.items);
            w.followLive();
            return self.typedIn(h, w.pane.block);
        }
        upload_paste.filesOf(self.alloc, value, .{ .host = h.handle, .block = w.pane.block, .drop = drops.wayOf(h, w.pane.session, w.pane.block) == .drop }, self.launches, .{ .ctx = self, .func = arrived });
    }

    fn startUpload(self: *Window, h: *store_mod.Host, to: Target, files: []upload.File) void {
        self.take(to.block);
        const batch = upload.Batch.create(self.alloc, .raw, files, h.dialTry(), self.store.wake) catch {
            upload.freeFiles(self.alloc, files);
            return c.gtk_widget_error_bell(self.window);
        };
        const owner = self.wait(.upload) orelse {
            batch.destroy();
            return c.gtk_widget_error_bell(self.window);
        };
        self.upload_serial += 1;
        self.uploads.append(self.alloc, .{ .to = to, .serial = self.upload_serial, .owner = owner, .job = .{ .sending = batch } }) catch {
            self.unwait(owner);
            return batch.destroy();
        };
        self.showUpload(&self.uploads.items[self.uploads.items.len - 1]);
        self.showUploads();
    }

    fn startDrop(self: *Window, h: *store_mod.Host, to: Target, files: []upload.File) void {
        const local = self.blockIsLocal(to.session, to.block);
        const args = drops.args(self.arena.allocator(), files, local) catch return self.abandonDrop(.{ .asking = files });
        self.askDrop(h, to, args, .{ .asking = files }, if (local) null else .{});
    }

    fn placeLifted(self: *Window, h: *store_mod.Host, to: Target, items: []const store_mod.Item) void {
        const args = drops.fitting(self.arena.allocator(), items) catch return c.gtk_widget_error_bell(self.window);
        const first = self.alloc.dupe(u8, items[0].called()) catch return c.gtk_widget_error_bell(self.window);
        self.askDrop(h, to, args, .{ .placing = .{ .first = first, .count = items.len } }, null);
    }

    fn askDrop(self: *Window, h: *store_mod.Host, to: Target, fitting: ?drops.Args, job: UploadJob, sent: ?upload.Progress) void {
        self.take(to.block);
        var tb: [600]u8 = undefined;
        const args = fitting orelse {
            self.upload_serial += 1;
            self.toasts.show(transfers.copyFailed(self.upload_serial, null, transfers.too_many_items, &tb));
            return job.deinit(self.alloc);
        };
        var method_buf: [128]u8 = undefined;
        const method = h.screenMethod(&method_buf, "drop", to.session, to.block) orelse return self.abandonDrop(job);
        const owner = self.wait(.upload) orelse return self.abandonDrop(job);
        self.upload_serial += 1;
        self.uploads.append(self.alloc, .{ .to = to, .serial = self.upload_serial, .owner = owner, .job = job }) catch {
            self.unwait(owner);
            return self.abandonDrop(job);
        };
        if (h.blockCall(method, to.session, to.block, args, .{ .reply = .{ .owner = owner } }) == null) return self.endUpload(self.uploads.items.len - 1, .{ .failed = transfers.copyFailed(self.upload_serial, job.first(), transfers.host_dropped, &tb) });
        if (!h.hasTerminalCreator(to.session, to.block)) self.toasts.show(transfers.copying(self.upload_serial, job.first(), job.count(), sent, &tb));
    }

    fn abandonDrop(self: *Window, job: UploadJob) void {
        job.deinit(self.alloc);
        c.gtk_widget_error_bell(self.window);
    }

    fn copyAnswered(self: *Window, i: usize, o: store_mod.Outcome) void {
        const u = &self.uploads.items[i];
        var tb: [600]u8 = undefined;
        if (!o.ok()) return self.endUpload(i, .{ .failed = transfers.copyFailed(u.serial, if (transfers.paneGone(o.text())) u.job.first() else null, transfers.copyFailure(.{ .refused = o.text() }), &tb) });
        const unsent: Ended = .{ .failed = transfers.copyFailed(u.serial, u.job.first(), "", &tb) };
        const answer = api.parse(drops.Answer, self.arena.allocator(), o.text()) catch return self.endUpload(i, unsent);
        if (u.job == .placing) {
            const name = if (u.job.count() == 1) u.job.first() else null;
            return self.endUpload(i, if (answer.asks()) .{ .failed = transfers.copyFailed(u.serial, name, transfers.copyFailure(.unreadable), &tb) } else .landed);
        }
        const files = u.job.asking;
        const asked = drops.asked(self.alloc, files, answer) catch return self.endUpload(i, unsent);
        u.job = .{ .asking = asked };
        if (asked.len == 0) return self.endUpload(i, .landed);
        const failed: Ended = .{ .failed = transfers.copyFailed(u.serial, asked[0].name, "", &tb) };
        const h = self.store.host(u.to.host) orelse return self.endUpload(i, failed);
        const batch = upload.Batch.create(self.alloc, .tar, asked, h.dialTry(), self.store.wake) catch return self.endUpload(i, failed);
        u.job = .{ .sending = batch };
        self.showUpload(u);
    }

    fn showUpload(self: *Window, u: *Upload) void {
        const batch = u.job.sending;
        u.shown = batch.progress();
        const closed = self.toasts.rowOf(.{ .upload = u.serial }) == null;
        if (batch.kind == .tar and closed) return;
        var tb: [600]u8 = undefined;
        self.toasts.show(switch (batch.kind) {
            .raw => transfers.uploading(u.serial, batch.files[0].name, batch.files.len, u.shown.done, &tb),
            .tar => transfers.copying(u.serial, batch.files[0].name, batch.files.len, u.shown, &tb),
        });
    }

    /// A drop or paste that sends nothing, and why. Takes the refusal.
    fn refuseUpload(self: *Window, r: upload_paste.Refused) void {
        defer self.alloc.free(r.name);
        var bb: [600]u8 = undefined;
        var tb: [600]u8 = undefined;
        self.upload_serial += 1;
        const why = transfers.uploadRefusal(&bb, r.name, r.why);
        self.toasts.show(if (r.why == .unreadable) transfers.copyFailed(self.upload_serial, r.name, why, &tb) else transfers.uploadFailed(self.upload_serial, why));
    }

    fn endUpload(self: *Window, i: usize, how: Ended) void {
        var u = self.uploads.swapRemove(i);
        if (u.job == .sending) u.shown = u.job.sending.progress();
        self.unwait(u.owner);
        self.toasts.dismiss(.{ .upload = u.serial });
        if (how == .failed) self.toasts.show(how.failed);
        if (runningUpload(&u)) |held| self.uploaded.end(self.alloc, held, switch (how) {
            .landed => .landed,
            .cancelled => .cancelled,
            .host_gone => .{ .failed = transfers.host_dropped },
            .failed => |toast| .{ .failed = toast.body },
        }) catch {};
        u.job.deinit(self.alloc);
        self.showUploads();
    }

    /// Ends every upload or download in `list` to h, or every one when h is
    /// null, as `end` ends one.
    fn dropAll(self: *Window, list: anytype, h: ?*store_mod.Host, comptime end: anytype, how: anytype) void {
        var i = list.items.len;
        while (i > 0) {
            i -= 1;
            if (h == null or list.items[i].to.host == h.?.handle) end(self, i, how);
        }
        if (h == null) list.clearAndFree(self.alloc);
    }

    fn cancelUpload(self: *Window, serial: u64) void {
        for (self.uploads.items, 0..) |u, i| if (u.serial == serial) {
            if (u.job == .sending and u.job.sending.kind == .tar) return u.job.sending.cancel();
            return self.endUpload(i, .cancelled);
        };
    }

    fn serveUploads(self: *Window) void {
        var i = self.uploads.items.len;
        while (i > 0) {
            i -= 1;
            const u = &self.uploads.items[i];
            const batch = switch (u.job) {
                .asking, .placing => continue,
                .sending => |batch| batch,
            };
            const state = batch.outcome();
            if (state != .running) {
                var tb: [600]u8 = undefined;
                const current = batch.files[@min(batch.progress().done, batch.files.len - 1)];
                self.endUpload(i, if (state != .failed) .landed else .{ .failed = switch (batch.kind) {
                    .raw => transfers.uploadFailed(u.serial, transfers.uploadFailure(state.failed)),
                    .tar => transfers.copyFailed(u.serial, current.name, transfers.copyFailure(state.failed), &tb),
                } });
                continue;
            }
            const moved = batch.progress();
            if (!std.meta.eql(moved, u.shown)) {
                if (batch.kind == .tar or moved.done != u.shown.done) self.showUpload(u) else u.shown = moved;
                self.showUploads();
            }
            const index = batch.takeWant() orelse continue;
            const f = batch.files[index];
            const h = self.store.host(u.to.host) orelse {
                batch.give(null, transfers.uploadFailure(.host_canceled));
                continue;
            };
            if (h.joined) |shown| if (h.sessionOf(u.to.block)) |now| if (now.eql(shown)) {
                u.to.session = now;
            };
            const reply: store_mod.Purpose = .{ .reply = .{ .owner = u.owner } };
            const sent = switch (batch.kind) {
                .raw => h.blockCall("com.superlogical.terminal.upload_begin", u.to.session, u.to.block, .{ .ref = f.ref, .name = f.name, .size = f.size, .batch = batch.id[0..], .count = batch.files.len, .index = index }, reply),
                .tar => h.callWith("data.connect", .{ .session_id = u.to.session, .block_id = u.to.block, .data_ref_id = f.ref, .subprotocol = rex_data.tunnel_subprotocol }, reply),
            };
            if (sent == null) batch.give(null, transfers.uploadFailure(.host_canceled));
        }
    }

    fn leaving(self: *const Window, v: *const api.View) bool {
        const f = self.follow orelse return false;
        return f.arrival != null and std.meta.eql(self.tabs.session, v.session_id) and std.meta.eql(self.tabs.window, f.window) and v.window(f.window.?) == null;
    }

    fn settleFollow(self: *Window) void {
        if (self.follow) |*f| if (self.follows(f)) return;
        self.follow = null;
        self.ahead.end(self);
    }

    /// Shows where an answered follow lands, once the view holds it; a down
    /// ends it unlanded.
    fn follows(self: *Window, f: *Follow) bool {
        if (self.ahead.reading and self.store.now() >= f.until_ns) self.ahead.end(self);
        if (f.owner != null) return true;
        const h = self.store.host(f.host) orelse return false;
        if (!h.isUp()) return false;
        const s = f.session orelse return false;
        if (h.session(s) == null) return f.arrival == null;
        if (f.block) |b| {
            if (!std.meta.eql(h.joined, f.session)) {
                if (f.left) return false;
                h.attach(s);
                return true;
            }
            self.ahead.send(.{ .host = f.host, .session = s, .block = b }, self);
        }
        if (f.arrival) |a| {
            const v = h.view(s) orelse return true;
            const settled = f.revision != null and v.revision >= f.revision.?;
            const win = v.window(f.window.?) orelse return !settled;
            if (!settled and (win.layerOf(a.block) == null or (a.alone and win.blockCount() > 1))) return true;
        }
        if (!f.left and !self.place.isShown(h.key, s)) {
            const ask_for = self.showSessionBy(h, s, f.picked);
            if (f.nav == .none) ask(h, ask_for);
        }
        const v = h.view(s) orelse return f.window != null or f.block != null;
        const reached = if (f.revision) |made_at| v.revision >= made_at else false;
        if (!f.left) if (f.window) |w| {
            if (v.window(w) == null) return !reached;
            const ask_for = self.showTabBy(h, s, w, f.picked);
            if (f.nav == .none) ask(h, ask_for);
        };
        const b = f.block orelse return false;
        if (self.ahead.waits() or !(f.left or reached or v.windowOf(b) != null)) return true;
        self.ahead.land(.{ .host = f.host, .session = s, .block = b }, self);
        return false;
    }

    /// The palette: desk's root list, for what the shown place
    /// offers.
    fn askActions(self: *Window, theirs: bool) void {
        var ctx = self.keyCtx();
        ctx.theirs = theirs;
        const list = rows.root(self.arena.allocator(), self.rowsInput(), ctx, &self.keymap) catch return;
        self.openPicks(.actions, "", list, .{ .placeholder = "Search commands, sessions, and tabs\u{2026}", .root = true, .theirs = theirs });
    }

    fn openPicks(self: *Window, asking: Asking, chip: []const u8, list: rows.Picks, opts: palette.Opts) void {
        const picks = self.arena.allocator().alloc(palette.Pick, list.targets.len) catch return;
        for (list.targets, picks) |t, *p| p.* = .{ .desk = t };
        self.palette.openList(asking, chip, list.items, picks, opts);
    }

    /// Go to Directory…: the folders of the focused pane's directory, listed
    /// by its program like Insert Path's, in the palette. Right or Tab goes
    /// into the highlighted folder, Backspace on nothing typed up one, and
    /// Return opens a new tab in the highlighted folder or the one shown.
    fn goToDirectory(self: *Window, h: *store_mod.Host, s: api.SessionId, f: api.BlockId, theirs: bool) void {
        self.folderEnd();
        self.folder = .{ .host = h.handle, .session = s, .block = f, .arena = .init(self.alloc), .theirs = theirs };
        self.listFolder("");
    }

    fn folderEnd(self: *Window) void {
        const d = if (self.folder) |*held| held else return;
        if (d.owner) |owner| self.unwait(owner);
        d.arena.deinit();
        self.folder = null;
    }

    /// Go to Directory ends as a cancel would, its list closed.
    fn dropFolder(self: *Window) void {
        self.folderEnd();
        if (self.palette.asking == .directory) self.palette.close();
    }

    /// Asks for `path`'s folders ("" is the program's own directory), and
    /// shows the palette waiting for them; the listing asked before is
    /// dropped.
    fn listFolder(self: *Window, path: []const u8) void {
        const d = if (self.folder) |*held| held else return;
        if (d.owner) |owner| self.unwait(owner);
        const owner = self.wait(.directory);
        d.owner = owner;
        const h = self.store.host(d.host);
        if (owner == null or h == null or InsertPathView.listDir(h.?, d.session, d.block, path, "", false, owner.?) == null) {
            if (owner) |held| self.unwait(held);
            d.owner = null;
            d.listing.status = .denied;
            d.folders = &.{};
        }
        self.showFolders();
    }

    fn folderListed(self: *Window, o: store_mod.Outcome) void {
        const d = if (self.folder) |*held| held else return;
        self.unwait(o.owner);
        d.owner = null;
        var next = std.heap.ArenaAllocator.init(self.alloc);
        const listing = if (o.ok()) api.parse(insert_path.Listing, next.allocator(), o.text()) catch null else null;
        d.arena.deinit();
        d.arena = next;
        d.listing = listing orelse .{ .status = .denied };
        d.folders = insert_path.folders(d.arena.allocator(), d.listing) catch &.{};
        if (self.palette.asking == .directory) self.showFolders();
    }

    fn showFolders(self: *Window) void {
        const d = if (self.folder) |*held| held else return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        var items: std.ArrayList(palette.Item) = .empty;
        if (d.owner == null) for (d.folders) |row| items.append(a, .{ .title = row.label, .icon = "folder-symbolic", .opens = true }) catch return;
        const where = insert_path.tilde(a, d.listing.home, d.listing.path) catch "";
        const typed_so_far = if (d.owner == null and self.palette.asking == .directory) a.dupe(u8, g.editableText(self.palette.entry)) catch "" else "";
        self.palette.openList(.directory, "Go to Directory…", items.items, &.{}, .{ .value = typed_so_far, .placeholder = where, .back = true, .folders = true, .hint = if (d.owner != null) "Loading folders…" else insert_path.notice(d.listing) });
    }

    fn folderChosen(self: *Window, index: usize) void {
        const d = self.folder orelse return;
        if (index < d.folders.len) self.folderOpen(d.folders[index].abs);
    }

    fn folderEnter(self: *Window, index: usize) void {
        const d = self.folder orelse return;
        if (index < d.folders.len) self.listFolder(d.folders[index].abs);
    }

    /// Backspace on nothing typed: up a folder, and from the root back to the commands.
    fn folderUp(self: *Window) void {
        const d = self.folder orelse return;
        if (insert_path.parent(d.listing.path)) |up| return self.listFolder(up);
        self.folderEnd();
        self.askActions(d.theirs);
    }

    /// Return with no folder highlighted opens the folder shown, once it is listed.
    fn folderHere(self: *Window) void {
        const d = self.folder orelse return;
        if (d.owner != null or d.listing.path.len == 0) return self.showFolders();
        self.folderOpen(d.listing.path);
    }

    fn folderOpen(self: *Window, path: []const u8) void {
        const d = self.folder orelse return;
        defer self.folderEnd();
        const h = self.store.host(d.host) orelse return;
        self.callFollow(h, "session.new_window", .{ .session_id = d.session, .layout = new_terminal.shell(h, self.cfg.config.terminal, path), .focus = true }, d.session, .tab_new, true);
    }

    /// Change Shortcut…: every action by category
    /// with its chords or None, each opening the recorder.
    fn askShortcuts(self: *Window) void {
        _ = self.shortcut_arena.reset(.retain_capacity);
        const a = self.shortcut_arena.allocator();
        const list = shortcuts_mod.rows(a, &self.keymap) catch return;
        const items = a.alloc(palette.Item, list.len) catch return;
        const picks = a.alloc(palette.Pick, list.len) catch return;
        for (list, items, picks) |row, *item, *p| {
            item.* = .{ .title = row.title, .words = row.target.name, .chord = row.chords, .opens = true, .head = row.category };
            p.* = .{ .shortcut = row };
        }
        self.palette.openList(.shortcuts, "Change Shortcut", items, picks, .{ .placeholder = "Search actions\u{2026}", .headed = true });
    }

    /// The recorder for a row: "Press a shortcut for <title>" over what the
    /// action has now.
    fn askRecord(self: *Window, row: shortcuts_mod.Row) void {
        var buf: [160]u8 = undefined;
        const held = if (std.mem.eql(u8, row.chords, shortcuts_mod.none)) shortcuts_mod.unset else row.chords;
        self.palette.openText(.{ .record = row }, row.title, .{ .record = true, .placeholder = std.fmt.bufPrint(&buf, "Press a shortcut for {s}", .{row.title}) catch "Press a shortcut", .note = held });
    }

    /// Ctrl+Return on a command of the palette: the recorder for it, after
    /// the palette's own row for the action.
    fn changeKeybinding(self: *Window, picks: []const palette.Pick, index: usize) void {
        if (index >= picks.len) return;
        const name: []const u8, const title: []const u8 = switch (picks[index]) {
            .desk => |p| switch (p) {
                .action => |action| .{ actions.spec(action).name, actions.spec(action).title },
                .server => |action| .{ action, self.keymap.serverTitle(action) },
                else => return,
            },
            else => return,
        };
        _ = self.shortcut_arena.reset(.retain_capacity);
        const row = shortcuts_mod.single(self.shortcut_arena.allocator(), &self.keymap, name, title) catch return;
        self.askRecord(row);
    }

    /// Settings › Shortcuts' button on a row: the recorder, in the main
    /// window, where the palette is, for the target's row as desk lists it now.
    pub fn recordShortcut(self: *Window, target: shortcuts_mod.Target) void {
        _ = self.shortcut_arena.reset(.retain_capacity);
        const list = shortcuts_mod.rows(self.shortcut_arena.allocator(), &self.keymap) catch return;
        for (list) |row| if (row.target.eql(target)) {
            c.gtk_window_present(@ptrCast(self.window));
            return self.askRecord(row);
        };
    }

    /// The recorder answered: the key rex spells, or none to clear. The
    /// shortcut is written first and kept only if the file is, then every
    /// host's keymap is asked for again with it.
    fn recorded(self: *Window, asked: Asking, spelled: []const u8) void {
        const row = asked.record;
        const before = self.shortcuts.entries;
        const change = self.shortcuts.record(row.target, if (spelled.len > 0) spelled else null) catch return self.toasts.show(notice.shortcutFailed("Out of memory."));
        switch (change) {
            .unchanged => {},
            .refused => |why| self.toasts.show(notice.shortcutFailed(why)),
            .changed => self.keepShortcuts(before),
        }
    }

    fn keepShortcuts(self: *Window, before: []const shortcuts_mod.Entry) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = self.shortcuts.text(a) catch return;
        self.prefs_save.saver.put(.{ .kind = .shortcuts, .path = self.shortcuts.target, .bytes = bytes }) catch {
            self.shortcuts.entries = before;
            return self.toasts.show(notice.shortcutFailed("Out of memory."));
        };
        self.store.setRecorded(self.shortcuts.entries);
    }

    pub fn copyShortcutsLua(self: *Window) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const text = self.shortcuts.lua(arena.allocator()) catch return;
        self.setClipboard(text);
        self.toasts.show(notice.shortcuts_copied);
    }

    /// Reset All Shortcuts…: the question first.
    pub fn askResetShortcuts(self: *Window, over: *c.GtkWidget) void {
        popover.confirmDialog(over, .{
            .title = "Reset all shortcuts recorded here?",
            .body = "Every shortcut you recorded or removed in this app goes back to its default. Shortcuts from your configuration file are not affected.",
            .confirm = "Reset",
            .confirm_id = "go",
        }, &resetAnswered, self);
    }

    fn resetAnswered(_: *c.AdwAlertDialog, response: [*:0]const u8, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        if (std.mem.eql(u8, std.mem.span(response), "go")) self.resetShortcuts();
    }

    pub fn resetShortcuts(self: *Window) void {
        const before = self.shortcuts.entries;
        if (!self.shortcuts.reset()) return;
        self.keepShortcuts(before);
        self.toasts.show(notice.shortcuts_reset);
    }

    /// shortcuts.json, if it couldn't be read: said once, with the file to open.
    fn showShortcutsProblem(self: *Window) void {
        if (self.shortcuts.unreadable.len == 0) return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        self.toasts.show(notice.shortcutsUnreadable(arena.allocator(), self.shortcuts.unreadable, self.config_dir != null) catch return);
    }

    /// Go to Anything… on Blocks, or View Activity… on Activity: every
    /// host's sessions, tabs and Activity.
    fn askAnything(self: *Window, segment: u2) void {
        const any = rows.anything(self.arena.allocator(), self.rowsInput()) catch return;
        self.openPicks(.rows, "", any, .{ .placeholder = "Search sessions, tabs, and panes\u{2026}", .ticked = any.ticks, .segments = &.{ "Sessions", "Blocks", "Activity" }, .segment = segment });
    }

    /// A host action's pick, "Choose a host…": the disconnected hosts for
    /// Connect, the others for the rest, in the sidebar's order.
    fn askHostPick(self: *Window, action: actions.Action) void {
        const arena = self.arena.allocator();
        const choose = "Choose a host\u{2026}";
        const flavor = actions.flavorOf(action);
        const list = (if (flavor) |f| rows.audioPick(arena, &self.audio.lines, f) else rows.hostPick(arena, self.store, action)) catch return;
        if (list.items.len == 0) return;
        if (flavor == null) return self.openPicks(.{ .host_pick = action }, choose, list, .{});
        self.openPicks(.{ .host_pick = action }, actions.spec(action).title, list, .{ .placeholder = choose, .ticked = list.ticks, .settles = true });
    }

    fn hostPicked(self: *Window, action: actions.Action, host: store_mod.HostHandle, was_ticked: bool) void {
        if (actions.flavorOf(action)) |flavor| {
            _ = self.audio.lines.turn(host, flavor, !was_ticked);
            return;
        }
        self.hostDo(action, self.store.host(host) orelse return, true);
    }

    /// What a host action does to a host: Switch Host shows it, Disconnect
    /// ends its link and Connect resumes it, Remove and Edit ask first.
    fn hostDo(self: *Window, a: actions.Action, h: *store_mod.Host, picked: bool) void {
        switch (a) {
            .host_switch => self.switchHost(h, picked),
            .host_disconnect => {
                if (!h.disconnectable()) return;
                self.audio.lines.off(h.handle);
                self.forgetHost(h);
                self.store.disconnect(h) catch return;
                self.refresh();
            },
            .host_connect => {
                self.store.connect(h);
                self.refresh();
            },
            .host_remove => self.askRemove(h),
            .host_edit => self.editHost(h),
            .session_new => if (h.isUp()) self.newSession(h, null, picked),
            else => {},
        }
    }

    /// A new session on h, with one tab of the shell, shown once rex makes it.
    fn newSession(self: *Window, h: *store_mod.Host, label: ?[]const u8, picked: bool) void {
        const dir = new_terminal.defaultFolder(self.arena.allocator(), self.cfg.config.terminal.default_folder) catch return;
        self.callFollow(h, "session.create", .{ .label = label, .initial_windows = .{.{ .layout = new_terminal.shell(h, self.cfg.config.terminal, dir) }} }, null, .session_new, picked);
    }

    /// Switch Host: the session last shown on the host this run, else its
    /// first; a host with none, or not up, is shown as it is.
    fn switchHost(self: *Window, h: *store_mod.Host, picked: bool) void {
        if (h.conn == .paused) return;
        const k = h.key orelse return;
        if (picked) self.endFollow();
        if (self.place.lastShown(k, if (h.isUp() and h.synced) self.sessionIds(h) else &.{})) |s| return ask(h, self.showSessionBy(h, s, picked));
        self.place.showHost(k);
        self.refresh();
    }

    /// Add Remote Host…: the address box, which says Connect to “…” or why
    /// the address can't be dialled.
    fn askAddHost(self: *Window) void {
        const own = self.store.ownHost() orelse return;
        if (!own.isUp()) return;
        self.palette.openText(.add_host, "Add Host", .{ .placeholder = "ssh://me@host, https://host, /sock", .box = .{ .address = .{ .local = own.isThisComputer() } } });
    }

    /// The footer's host button: the menu of hosts the lists show.
    fn rowHosts(self: *Window, anchor: *c.GtkWidget) void {
        self.menu_target = null;
        self.menu_len = rows.filterMenu(&self.menu_items, &self.menu_text, self.store, self.choices.hosts).len;
        self.popovers.openMenu(.{ .widget = anchor }, self.menu_items[0..self.menu_len], &self.keymap, .{ .ctx = self, .func = hostsPicked });
    }

    fn hostsPicked(ctx: *anyopaque, pick: popover.Pick) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (pick.item >= self.menu_len) return;
        const choice: rows.HostPick = switch (self.menu_items[pick.item].do) {
            .hosts_all => .all,
            .hosts_online => .online,
            .host_pick => |i| .{ .host = (rows.filterHost(self.store, i) orelse return).key orelse return },
            else => return,
        };
        self.choices.pickHost(choice) catch return;
        self.refresh();
    }

    /// A dragged row over another: whether it lands there and, with
    /// `lands`, the call that lands it. A tab moved to another session is
    /// shown once it is there, as a new tab is.
    fn rowDropped(self: *Window, dragged: rows.Key, over: rows.Key, below: bool, lands: bool) bool {
        const landing = rows.drop(self.store, self.listed, dragged, over, below) orelse return false;
        if (!lands) return true;
        switch (landing) {
            .move_window => |m| {
                const h = self.store.host(m.host) orelse return false;
                self.callFollow(h, "session.move_window", .{ .session_id = m.session, .window_id = m.window, .before_window_id = m.before }, m.session, .tab_move, true);
                if (self.follow) |*f| f.window = m.window;
            },
            .transfer => |t| {
                const h = self.store.host(t.host) orelse return false;
                self.callFollow(h, "session.transfer_window", .{ .session_id = t.from, .window_id = t.window, .to_session_id = t.to, .before_window_id = t.before, .focus = true }, t.to, .tab_move, true);
                if (self.follow) |*f| f.window = t.window;
            },
            .move_session => |m| _ = (self.store.host(m.host) orelse return false).callWith("session.move", .{ .session_id = m.session, .before_session_id = m.before }, .{ .act = .session_move }),
        }
        return true;
    }

    pub fn openAddHost(self: *Window, parent: *c.GtkWidget) void {
        const own = self.store.ownHost() orelse return;
        if (!own.isUp()) return;
        const blank: hosts.Change = .{ .label = "", .url = "", .icon = hosts.icon_names[0] };
        self.openHostSheet(parent, .add, null, blank, own);
    }

    fn openHostSheet(self: *Window, parent: *c.GtkWidget, kind: hosts.HostSheet, editing: ?store_mod.HostHandle, start: hosts.Change, own: *const store_mod.Host) void {
        if (self.edit) |d| d.close();
        self.editing = editing;
        self.edit = edit_host.Dialog.open(self.alloc, parent, kind, start, own.isThisComputer(), .{ .ctx = self, .save = if (kind == .add) addSaved else editSaved, .remove = editRemoved, .closed = editClosed }) catch null;
    }

    fn addSaved(ctx: *anyopaque, change: hosts.Change) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.addHost(change);
    }

    /// Puts the host on the desk's own server, which lists it for every
    /// client; the id is nom's, so a resent put changes nothing.
    fn addHost(self: *Window, change: hosts.Change) void {
        const own = self.store.ownHost() orelse return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        var id_buf: [hosts.id_len]u8 = undefined;
        var random: [10]u8 = undefined;
        os.io().random(&random);
        const id = hosts.newId(&id_buf, os.realNow(), &random);
        const fields = hosts.addFields(a, change, id, std.mem.span(c.g_get_host_name())) catch return;
        if (own.callWith("hosts.put", .{ .host = fields }, .{ .act = .host_add }) == null) return;
        self.added.add(self.alloc, id) catch {};
        self.store.added.add(self.store.alloc, id) catch {};
    }

    fn settleAdded(self: *Window, h: *store_mod.Host) void {
        switch (hosts.stage(h)) {
            .connecting, .reconnecting, .paused => return,
            .up => {},
            .failed => {
                var arena = std.heap.ArenaAllocator.init(self.alloc);
                defer arena.deinit();
                const a = arena.allocator();
                const t = (hosts.trouble(a, h, addressOf(h), self.start.state) catch null) orelse return;
                self.toasts.show(.{
                    .key = .{ .host_unreachable = h.handle },
                    .kind = .@"error",
                    .icon = .@"error",
                    .title = std.fmt.allocPrint(a, "Couldn\u{2019}t connect to {s}", .{h.name}) catch return,
                    .body = t.body,
                    .buttons = .{ .{ .label = "Try Again", .id = 1 }, null },
                });
            },
        }
        self.added.remove(self.alloc, h.listed_id);
    }

    /// Remove Host…: an alert; the server keeps the host's sessions.
    fn askRemove(self: *Window, h: *store_mod.Host) void {
        if (h.listed_id.len == 0) return;
        self.removing = h.handle;
        var buf: [160]u8 = undefined;
        const heading = std.fmt.bufPrintSentinel(&buf, "Remove \"{s}\"?", .{h.name}, 0) catch return;
        popover.confirmDialog(self.dialogParent(), .{
            .title = heading,
            .body = "Removing a host leaves its sessions running on the remote server.",
            .confirm = "Remove",
            .confirm_id = "remove",
        }, &removeAnswered, self);
    }

    fn removeAnswered(_: *c.AdwAlertDialog, response: [*:0]const u8, data: ?*anyopaque) callconv(.c) void {
        const self: *Window = @ptrCast(@alignCast(data));
        const handle = self.removing orelse return;
        self.removing = null;
        if (!std.mem.eql(u8, std.mem.span(response), "remove")) return;
        const h = self.store.host(handle) orelse return;
        const own = self.store.ownHost() orelse return;
        self.audio.lines.off(handle);
        _ = own.callWith("hosts.remove", .{ .id = h.listed_id }, .{ .act = .host_update });
    }

    fn editHost(self: *Window, h: *store_mod.Host) void {
        const own = self.store.ownHost() orelse return;
        if (h.listed_id.len == 0) return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const start = hosts.startOf(arena.allocator(), own.hosts_body, h.listed_id) catch return;
        self.openHostSheet(self.dialogParent(), .edit, h.handle, start, own);
    }

    fn editSaved(ctx: *anyopaque, change: hosts.Change) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.store.host(self.editing orelse return) orelse return;
        const own = self.store.ownHost() orelse return;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const put = hosts.edited(arena.allocator(), own.hosts_body, h.listed_id, change) catch return;
        _ = own.call("hosts.put", put, .{ .act = .host_update });
    }

    fn editRemoved(ctx: *anyopaque) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        const h = self.store.host(self.editing orelse return) orelse return;
        if (self.edit) |d| d.close();
        self.askRemove(h);
    }

    fn editClosed(ctx: *anyopaque) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        self.edit = null;
        self.editing = null;
    }

    fn askHosts(self: *Window) void {
        const list = rows.upHosts(self.arena.allocator(), self.store) catch return;
        self.openPicks(.rows, actions.spec(.session_new_on_host).title, list, .{});
    }

    /// Change Session…: desk's session list under its hosts' headings; a
    /// query that matches no session offers to create one by that name.
    fn askSessions(self: *Window) void {
        const list = rows.sessionList(self.arena.allocator(), self.rowsInput(), &self.keymap) catch return;
        const h = self.shownHost() orelse self.store.ownHost();
        self.openPicks(.{ .session = if (h) |on| on.handle else null }, "Session", list, .{ .placeholder = "Filter or create\u{2026}", .ticked = list.ticks, .create = actions.spec(.session_new).title, .counted = list.ticks.len, .headed = true });
    }

    fn askTabs(self: *Window, at: Here, asking: Asking, prompt: []const u8, moving_from: ?api.WindowId) void {
        const list = rows.tabList(self.arena.allocator(), at.h, at.s, moving_from, self.cfg.config.titles.prefer_generated) catch return;
        self.openPicks(asking, prompt, list, .{ .placeholder = "Filter tabs…", .headed = true });
    }

    fn askText(self: *Window, asking: Asking, prompt: []const u8, initial: []const u8) void {
        self.palette.openText(asking, prompt, .{ .value = initial, .select = true });
    }

    /// Rename Tab's box: the tab's title, selected, and
    /// Restore Default Title while the tab has a name.
    fn renameTab(self: *Window, h: *store_mod.Host, s: api.SessionId, w: api.WindowId) void {
        const win = (h.view(s) orelse return).window(w) orelse return;
        var buf: title_mod.Buf = undefined;
        const shown = title_mod.tab(win, if (win.focused_block_id) |b| h.factsOf(b) else null, self.cfg.config.titles.prefer_generated, &buf);
        self.palette.openText(.{ .rename_tab = .{ .host = h.handle, .session = s, .window = w } }, "", .{ .value = shown, .select = true, .placeholder = "Type a new tab name", .box = .{ .rename = .{ .title = shown, .named = title_mod.windowNamed(win) } } });
    }

    fn chosen(self: *Window, asked: Asking, picks: []const palette.Pick, index: usize) void {
        if (asked == .prompt) return self.promptChosen(index);
        if (asked == .theme) return self.themeChosen(asked.theme, index);
        if (asked == .directory) return self.folderChosen(index);
        if (asked == .host_login) return switch (links.loginAct(self.palette.items, index)) {
            .open => |url| self.openLink(url),
            .copy => |url| self.setClipboard(url),
        };
        if (asked == .host_question) return self.answerQuestion(asked.host_question, "yes");
        if (asked == .forward_port) return self.typed(asked, self.palette.items[index].title);
        if (index >= picks.len) return;
        const pick = picks[index];
        switch (pick) {
            .desk => |p| switch (p) {
                .action => |action| {
                    const theirs = self.palette.opts.theirs;
                    self.run(.{ .action = action, .theirs = theirs });
                    // A list the command opened goes back to the commands.
                    if (self.palette.open and !self.palette.asks_text) {
                        self.palette.opts.back = true;
                        self.palette.opts.theirs = theirs;
                    }
                },
                .go => |target| if (asked == .move_to_tab) self.moveToTab(asked.move_to_tab.session, asked.move_to_tab.block, target.tab) else self.go(target, true),
                .server => |action| self.runNamed(action, .{}, null, "palette"),
                .host => |h| if (asked == .host_pick) self.hostPicked(asked.host_pick, h, self.palette.ticks[index]),
                .new_session => |h| {
                    const host = self.store.host(h) orelse return;
                    if (host.isUp()) self.newSession(host, null, true);
                },
                .setting => |setting| if (setting.to) |to| self.setSetting(setting.row, to) else self.askSetting(setting.row),
            },
            .shortcut => |row| self.askRecord(row),
            .close_forward => |t| self.closeForward(t),
        }
    }

    fn typed(self: *Window, asked: Asking, text: []const u8) void {
        if (asked == .prompt) {
            const r = prompts.textResult(self.alloc, text) catch return;
            defer self.alloc.free(r);
            return self.promptAnswer(r);
        }
        if (asked == .setting) return self.setSetting(asked.setting, .{ .typed = text });
        if (asked == .add_host) return self.addHost(.{ .label = "", .url = text, .icon = hosts.icon_names[0] });
        const h = self.store.host(switch (asked) {
            .session => |host| host orelse return,
            inline .rename_session, .rename_tab, .rename_pane, .forward_port => |to| to.host,
            else => return,
        }) orelse return;
        switch (asked) {
            .rename_session => |to| _ = h.callWith("session.set_label", .{ .session_id = to.session, .label = text }, .{ .act = .rename }),
            .rename_tab => |t| _ = h.callWith("session.set_window_label", .{ .session_id = t.session, .window_id = t.window, .label = text }, .{ .act = .rename }),
            .rename_pane => |b| _ = h.callWith("session.set_block_label", .{ .session_id = b.session, .block_id = b.block, .label = text }, .{ .act = .rename }),
            .forward_port => |to| _ = self.forwardTyped(h, to.session, text),
            .session => if (h.isUp()) self.newSession(h, text, true),
            else => {},
        }
    }

    /// Forward Port…: the box asks for a port on the shown host, for its
    /// shown session.
    fn forwardPort(self: *Window) void {
        const h = self.shownHost() orelse self.store.ownHost() orelse return;
        if (!h.isUp()) return;
        var buf: [200]u8 = undefined;
        const s = self.forwardSession(h);
        if (forwards.refusal(&buf, forward.Forwards.rexFound(), s != null, hosts.shownName(h))) |why| return self.toasts.show(forwards.failed("", why));
        const items = self.listeningRows(h, s.?) catch &.{};
        self.palette.openList(.{ .forward_port = .{ .host = h.handle, .session = s.? } }, "Forward Port", items, &.{}, .{ .placeholder = forwards.placeholder(&buf, hosts.shownName(h)), .box = .port });
    }

    fn listeningRows(self: *Window, h: *store_mod.Host, s: api.SessionId) ![]const palette.Item {
        const a = self.arena.allocator();
        var replies: std.ArrayList([]const u8) = .empty;
        for (h.listedBlocks(s)) |listed| {
            const b = listed.block_id orelse continue;
            if (self.blockIsLocal(s, b)) continue;
            if (h.factsOf(b)) |f| try replies.append(a, f.ports);
        }
        return forwards.portRows(a, replies.items, &self.fwd, self.store.keyText(h.key orelse return &.{}), s);
    }

    pub fn forwardSession(self: *Window, h: *store_mod.Host) ?api.SessionId {
        return if (h.isUp() and self.place.shownHost(h.key)) self.place.session else null;
    }

    pub fn forwardTyped(self: *Window, h: *store_mod.Host, s: api.SessionId, text: []const u8) bool {
        var buf: [300]u8 = undefined;
        self.startForward(.{ .host = h.key orelse return false, .session = s, .target = forwards.target(&buf, text) orelse return false });
        return true;
    }

    fn forwardLink(self: *Window, h: *store_mod.Host, s: api.SessionId, url: []const u8) void {
        const lt = (forwards.linkTarget(url) catch return self.toasts.show(forwards.failed(url, forwards.bad_port))) orelse return;
        var tb: [300]u8 = undefined;
        const target = forwards.childTarget(&tb, lt) orelse return;
        self.startForward(.{ .host = h.key orelse return, .session = s, .target = target, .url = url });
    }

    fn portsChanged(self: *Window, h: *store_mod.Host, b: api.BlockId, payload: std.json.Value) void {
        const key = self.store.keyText(h.key orelse return);
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        for (self.fwd.children.items, 0..) |*ch, i| {
            const signed = if (ch.sign_in) |*si| si else continue;
            const block = signed.block orelse continue;
            if (ch.stopped or !std.mem.eql(u8, ch.host, key) or !block.eql(b)) continue;
            if (!forwards.signInOver(arena.allocator(), payload, ch.listen, &signed.seen)) continue;
            self.toasts.dismiss(.{ .forward = ch.pid });
            self.fwd.stop(i);
        }
    }

    /// One child per host, session and target: a live one is reused, its
    /// link opened at once or when it listens; else a new child starts.
    fn startForward(self: *Window, asked: forwards.Ask) void {
        const h = self.store.hostByKey(asked.host) orelse return c.gtk_widget_error_bell(self.window);
        // A forward is kept by its host's key, which a rename leaves alone.
        const key = self.store.keyText(asked.host);
        const listen = forwards.ownPort(asked.target);
        if (self.fwd.findTarget(key, asked.session, asked.target)) |i| if (asked.sign_in == null or self.fwd.children.items[i].listen == listen) {
            const ch = &self.fwd.children.items[i];
            const url = asked.url orelse {
                if (ch.port != null) self.showForwarding(ch);
                return;
            };
            if (ch.port != null) return self.openForwarded(ch, url);
            const held = self.alloc.dupe(u8, url) catch return;
            if (ch.open_url) |old| self.alloc.free(old);
            ch.open_url = held;
            return;
        };
        var pb: [4096]u8 = undefined;
        const rex = forward.Forwards.rexPath(&pb) orelse return self.sayNotStarted(h, asked, .no_rex);
        self.spawnForward(rex, h, asked, listen);
    }

    fn spawnForward(self: *Window, rex: [:0]const u8, h: *store_mod.Host, asked: forwards.Ask, listen: u16) void {
        const held: ?[]u8 = if (asked.url) |url| self.alloc.dupe(u8, url) catch return else null;
        const i = self.fwd.open(rex, self.store.keyText(asked.host), h.dialTry(), asked.session, asked.target, asked.bind, listen, nowMs(self)) catch |err| {
            if (held) |url| self.alloc.free(url);
            std.log.warn("{s}: forward not opened: {s}", .{ h.name, @errorName(err) });
            return self.sayNotStarted(h, asked, if (err == error.SshFailed) .no_tunnel else .not_run);
        };
        const ch = &self.fwd.children.items[i];
        ch.open_url = held;
        ch.sign_in = asked.sign_in;
        ch.out_watch = c.g_unix_fd_add(ch.out.?, c.G_IO_IN | c.G_IO_HUP | c.G_IO_ERR, &forwardSaid, self);
        ch.err_watch = c.g_unix_fd_add(ch.err.?, c.G_IO_IN | c.G_IO_HUP | c.G_IO_ERR, &forwardSaid, self);
        self.armForwardTimer();
    }

    fn showForwarding(self: *Window, ch: *const forward.Child) void {
        var buf: [600]u8 = undefined;
        self.toasts.show(forwards.forwarding(ch.pid, ch.target, ch.url(), &buf));
    }

    /// Opens a link through its forward; the URL is never logged.
    fn openForwarded(self: *Window, ch: *const forward.Child, url: []const u8) void {
        const lt = (forwards.linkTarget(url) catch return self.openLink(url)) orelse return self.openLink(url);
        const z = forwards.rewrite(self.alloc, ch.url(), url, lt) catch return;
        defer self.alloc.free(z);
        self.opener.open(self.opener.ctx, self, z);
    }

    /// A child printed where it listens, or ended: its row now shows as the
    /// desk's, or goes.
    fn forwardSaid(fd: c_int, _: c.GIOCondition, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        const i = self.fwd.childOf(fd) orelse return 0;
        const heard = self.fwd.read(i, fd);
        if (heard.event) |said| {
            const ch = &self.fwd.children.items[i];
            switch (said) {
                .listening => {
                    if (ch.open_url) |url| {
                        self.openForwarded(ch, url);
                        self.dropLink(ch);
                    }
                    self.showForwarding(ch);
                },
                .ended => |port| if (port == null and !ch.stopped) self.endedEarly(i),
            }
            self.armForwardTimer();
        }
        self.fwd.reap();
        self.refresh();
        return @intFromBool(heard.open);
    }

    /// A child that ended before it listened, unasked: when rex refused its
    /// own port here, one child on a free port takes its target and link
    /// over; else it says why. Read from a copy, as a new child can
    /// move the list.
    fn endedEarly(self: *Window, i: usize) void {
        const old = self.fwd.children.items[i];
        log.line(.main, "forward", "ended before it listened pid={d} reason={f}", .{ old.pid, log.q(old.why()) });
        const key = self.store.knownKey(old.host) orelse return;
        const h = self.store.hostByKey(key) orelse return;
        const asked = askOf(key, &old);
        var pb: [4096]u8 = undefined;
        const rex = forward.Forwards.rexPath(&pb);
        if (old.sign_in == null and forwards.freePortNext(old.listen, old.why()) and rex != null) {
            self.spawnForward(rex.?, h, asked, 0);
        } else {
            self.sayNotStarted(h, asked, .{ .ended = old.why() });
        }
        self.dropLink(&self.fwd.children.items[i]);
    }

    fn askOf(host: store_mod.HostKey, ch: *const forward.Child) forwards.Ask {
        return .{ .host = host, .session = ch.session, .target = ch.target, .url = ch.open_url, .bind = ch.bind, .sign_in = ch.sign_in };
    }

    fn sayNotStarted(self: *Window, h: *const store_mod.Host, asked: forwards.Ask, why: forwards.Why) void {
        self.forward_failures += 1;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        self.toasts.show(forwards.notStarted(arena.allocator(), self.forward_failures, hosts.shownName(h), asked, why) catch return);
    }

    fn dropLink(self: *Window, ch: *forward.Child) void {
        if (ch.open_url) |url| self.alloc.free(url);
        ch.open_url = null;
    }

    fn armForwardTimer(self: *Window) void {
        g.stopSource(&self.forward_timer);
        const at = self.fwd.nextDeadline() orelse return;
        const now = nowMs(self);
        self.forward_timer = c.g_timeout_add(@intCast(@min(if (at > now) at - now else 0, std.math.maxInt(u31))), &forwardLate, self);
    }

    fn forwardLate(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.forward_timer = 0;
        while (self.fwd.late(nowMs(self))) |i| {
            const ch = &self.fwd.children.items[i];
            self.fwd.stop(i);
            if (self.store.knownKey(ch.host)) |key| {
                if (self.store.hostByKey(key)) |h| self.sayNotStarted(h, askOf(key, ch), .late);
            }
            self.dropLink(ch);
        }
        self.armForwardTimer();
        return 0;
    }

    fn forwardButton(self: *Window, pid: i32, id: u32) void {
        self.toasts.dismiss(.{ .forward = pid });
        const i = self.fwd.findPid(pid) orelse return;
        switch (id) {
            forwards.copy_link => self.setClipboard(forwards.origin(self.fwd.children.items[i].url())),
            forwards.close_forward => self.fwd.stop(i),
            else => {},
        }
    }

    fn startDownload(self: *Window, h: *store_mod.Host, s: api.SessionId, b: api.BlockId, url: []const u8) void {
        if (!h.hasTerminalCreator(s, b)) return c.gtk_widget_error_bell(self.window);
        var buf: [4096]u8 = undefined;
        const path = transfers.downloadPath(&buf, url) orelse return;
        const to: Target = .{ .host = h.handle, .session = s, .block = b };
        const joined = if (h.joined) |at| at.eql(s) else false;
        const asked: ?[]u8 = if (joined) null else self.alloc.dupe(u8, path) catch return;
        const owner = (if (joined) self.beginDownload(h, to, path) else self.callWaiting(h, .download, "session.attach", .{ .session_id = s }, null)) orelse {
            if (asked) |p| self.alloc.free(p);
            return;
        };
        self.download_serial += 1;
        self.downloads.append(self.alloc, .{ .serial = self.download_serial, .to = to, .owner = owner, .asked = asked }) catch {
            if (asked) |p| self.alloc.free(p);
            self.unwait(owner);
        };
    }

    fn beginDownload(self: *Window, h: *store_mod.Host, to: Target, path: []const u8) ?store_mod.Owner {
        const ref = upload.newRef("download:");
        return self.callWaiting(h, .download, "com.superlogical.terminal.download_begin", .{ .session_id = to.session, .block_id = to.block, .args = .{ .ref = ref[0..], .path = path } }, null);
    }

    /// download_begin's answer: rex's refusal, or the ticket, and its file
    /// made off the main thread.
    fn downloadAnswered(self: *Window, i: usize, o: store_mod.Outcome) void {
        const d = &self.downloads.items[i];
        self.unwait(o.owner);
        d.owner = null;
        if (!o.ok()) return self.endDownload(i, transfers.downloadFailed(d.serial, o.text()));
        if (d.asked) |path| {
            d.asked = null;
            defer self.alloc.free(path);
            const h = self.store.host(d.to.host) orelse return self.endDownload(i, null);
            d.owner = self.beginDownload(h, d.to, path) orelse return self.endDownload(i, transfers.downloadFailed(d.serial, transfers.incomplete));
            return;
        }
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const A = struct { ticket: []const u8 = "", name: []const u8 = "" };
        const got = std.json.parseFromSliceLeaky(A, arena.allocator(), o.text(), .{ .ignore_unknown_fields = true }) catch A{};
        const ticket = rex_data.decodeTicket(got.ticket) catch return self.endDownload(i, transfers.downloadFailed(d.serial, "rex gave no ticket for the file."));
        const name = self.alloc.dupe(u8, transfers.fileName(got.name)) catch return self.endDownload(i, transfers.downloadFailed(d.serial, transfers.incomplete));
        const m = self.alloc.create(Making) catch {
            self.alloc.free(name);
            return self.endDownload(i, transfers.downloadFailed(d.serial, transfers.incomplete));
        };
        c.g_application_hold(@ptrCast(self.app));
        m.* = .{ .alloc = self.alloc, .app = g.ref(@as(*c.GApplication, @ptrCast(self.app))), .serial = d.serial, .ticket = ticket, .name = name, .dir = self.downloads_dir };
        if (g.inThread(*Making, *Making, m, Making.make, Making.free, null, fileMade, self)) return;
        c.g_application_release(m.app);
        m.free();
        self.endDownload(i, transfers.downloadFailed(d.serial, transfers.incomplete));
    }

    /// The file's answer, which comes on the main loop, as the task takes no
    /// cancellable: its download streams into it. A file no download took,
    /// its download ended or its window gone (`removed` ends every
    /// download), is deleted, and the hold goes either way.
    fn fileMade(ctx: ?*anyopaque, m: *Making) void {
        defer m.free();
        defer c.g_application_release(m.app);
        defer if (m.path) |path| deleteFile(m.app, path);
        const self: *Window = @ptrCast(@alignCast(ctx));
        const i = for (self.downloads.items, 0..) |d, i| {
            if (d.serial == m.serial) break i;
        } else return;
        const d = &self.downloads.items[i];
        const fd = m.fd orelse {
            var eb: [600]u8 = undefined;
            return self.endDownload(i, transfers.downloadFailed(d.serial, std.fmt.bufPrint(&eb, "nom couldn't create {s} in {s}.", .{ m.name, m.dir.? }) catch m.name));
        };
        const h = self.store.host(d.to.host) orelse return self.endDownload(i, transfers.downloadFailed(d.serial, transfers.incomplete));
        d.job = download.Download.create(self.alloc, fd, m.ticket, h.dialTry(), self.store.wake) catch return self.endDownload(i, transfers.downloadFailed(d.serial, transfers.incomplete));
        m.fd = null;
        d.path = m.path;
        m.path = null;
        var tb: [600]u8 = undefined;
        self.toasts.show(transfers.downloading(d.serial, std.fs.path.basename(d.path.?), &tb));
    }

    fn serveDownloads(self: *Window) void {
        var i = self.downloads.items.len;
        while (i > 0) {
            i -= 1;
            const d = &self.downloads.items[i];
            const job = d.job orelse continue;
            switch (job.outcome()) {
                .running => {},
                .failed => |why| {
                    log.line(.main, "download", "failed serial={d} why={s}", .{ d.serial, why });
                    self.endDownload(i, transfers.downloadFailed(d.serial, transfers.incomplete));
                },
                .done => {
                    var tb: [600]u8 = undefined;
                    self.toasts.show(transfers.downloaded(d.serial, std.fs.path.basename(d.path.?), &tb));
                    self.openFile(d.path.?);
                    if (self.downloaded.items.len == max_downloaded) self.alloc.free(self.downloaded.orderedRemove(0).path);
                    if (self.downloaded.append(self.alloc, .{ .serial = d.serial, .path = d.path.? })) d.path = null else |_| {}
                    var done = self.downloads.swapRemove(i);
                    done.deinit(self.alloc);
                },
            }
        }
    }

    /// Ends download i short of its file: its toast says why, or goes when
    /// t is null, and its partial file is unlinked.
    fn endDownload(self: *Window, i: usize, t: ?desk_toasts.Toast) void {
        var d = self.downloads.swapRemove(i);
        if (d.owner) |owner| self.unwait(owner);
        if (d.path) |p| deleteFile(@ptrCast(self.app), p);
        self.toasts.dismiss(.{ .download = d.serial });
        if (t) |toast| self.toasts.show(toast);
        d.deinit(self.alloc);
    }

    fn downloadButton(self: *Window, serial: u64, id: u32) void {
        if (id == transfers.cancel) {
            for (self.downloads.items, 0..) |d, i| if (d.serial == serial) return self.endDownload(i, null);
            return;
        }
        self.toasts.dismiss(.{ .download = serial });
        for (self.downloaded.items) |d| if (d.serial == serial) {
            const file = c.g_file_new_for_path(d.path.ptr).?;
            defer g.unref(file);
            const launcher = c.gtk_file_launcher_new(file).?;
            defer g.unref(launcher);
            c.gtk_file_launcher_open_containing_folder(launcher, @ptrCast(self.window), null, null, null);
        };
    }

    fn detachedClicked(self: *Window, h: *store_mod.Host, s: api.SessionId, b: api.BlockId) void {
        const listed = for (h.listedBlocks(s)) |lb| {
            if (lb.block_id) |id| if (id.eql(b)) break lb;
        } else return;
        if (listed.kind() == .tunnel) {
            const standing = rows.standing(h, s, &listed, self.ownForwards(), self.machine);
            if (standing == .hidden) return;
            var rb: [256]u8 = undefined;
            const route = if (h.factsOf(b)) |f| if (f.tunnel) |t| forwards.route(&rb, t) else "" else "";
            const prompt = if (standing == .orphaned) forwards.no_owner else if (route.len > 0) route else listed.label;
            return self.palette.openList(.rows, prompt, &.{.{ .title = "Close Forward" }}, &.{.{ .close_forward = .{ .host = h.handle, .session = s, .block = b } }}, .{});
        }
        const v = h.view(s) orelse return;
        const w = v.window(self.place.tab(v) orelse v.active_window_id orelse return) orelse return;
        self.callOwing(h, "session.move_block", .{ .session_id = s, .block_id = b, .anchor_block_id = anchorOf(w) orelse return, .direction = "horizontal", .side = "after" }, s, .{ w.window_id, null }, false);
        if (!self.place.isShown(h.key, s)) self.showSession(h, s);
        self.refresh();
    }

    /// Stops the desk's own forward, closes an orphan's block, and leaves
    /// another client's alone, read again now: the row may be stale.
    pub fn closeForward(self: *Window, t: Target) void {
        const h = self.store.host(t.host) orelse return;
        const listed = for (h.listedBlocks(t.session)) |lb| {
            if (lb.block_id) |id| if (id.eql(t.block)) break lb;
        } else return;
        switch (rows.standing(h, t.session, &listed, self.ownForwards(), self.machine)) {
            .mine => {
                const info = h.factsOf(t.block).?.tunnel.?;
                const port = forwards.loopbackPort(info.client_address).?;
                if (h.key) |k| if (self.fwd.findPort(self.store.keyText(k), t.session, port)) |i| self.fwd.stop(i);
            },
            .orphaned => _ = h.callWith("block.close", .{ .session_id = t.session, .block_id = t.block }, .{ .act = .pane }),
            .hidden => {},
        }
    }

    fn paletteClosed(ctx: *anyopaque, asked: Asking, picks: []const palette.Pick, answer: palette.Answer) void {
        const self: *Window = @ptrCast(@alignCast(ctx));
        if (asked == .prompt and (answer == .dismissed or answer == .replaced)) self.promptAnswer(prompts.cancelled);
        const left: ?store_mod.HostHandle = switch (asked) {
            .host_login => |handle| handle,
            .host_question => |q| if (q.serial != null and (answer == .dismissed or answer == .replaced)) q.host else null,
            else => null,
        };
        if (left) |handle| if (self.store.host(handle)) |h| self.noticeBack(h);
        if (answer == .replaced) return;
        self.tabs.grab();
        if (asked == .directory and (answer == .dismissed or answer == .typed)) self.folderEnd();
        switch (answer) {
            .dismissed, .replaced => {},
            .back => if (asked == .directory) self.folderUp() else self.askActions(self.palette.opts.theirs),
            .enter => |index| self.folderEnter(index),
            .here => self.folderHere(),
            .chosen => |index| self.chosen(asked, picks, index),
            .typed => |text| self.typed(asked, text),
            .secret => |text| if (asked == .host_question) self.answerQuestion(asked.host_question, text),
            .cancelled => if (asked == .host_question) self.cancelLogin(asked.host_question.host),
            .ticked => |ticks| self.ticked(ticks),
            .keybinding => |index| self.changeKeybinding(picks, index),
            .recorded => |spelled| self.recorded(asked, spelled),
            // A host heading's New Session, as New Session on Host… makes one.
            .add => |i| if (i < picks.len and picks[i] == .desk and picks[i].desk == .go) switch (picks[i].desk.go) {
                inline .session, .tab, .block => |t| {
                    const h = self.store.host(t.host) orelse return;
                    if (h.isUp()) self.newSession(h, null, true);
                },
                else => {},
            },
        }
    }

    fn ticked(self: *Window, ticks: []const bool) void {
        const op = self.prompt orelse return;
        var ids: std.ArrayList([]const u8) = .empty;
        defer ids.deinit(self.alloc);
        for (op.p.items, 0..) |it, i| if (i < ticks.len and ticks[i]) ids.append(self.alloc, it.id) catch return;
        const r = prompts.idsResult(self.alloc, ids.items) catch return;
        defer self.alloc.free(r);
        self.promptAnswer(r);
    }

    fn promptRequested(self: *Window, h: *store_mod.Host, payload: []const u8) void {
        var buf: [4096]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&buf);
        const p = prompts.Prompt.parse(self.alloc, payload) catch |err| {
            std.log.warn("{s}: a prompt not shown: {s}", .{ h.name, @errorName(err) });
            const id = prompts.callId(fba.allocator(), payload) orelse return;
            _ = h.call("client.reply", prompts.refuse(fba.allocator(), id, "not_supported", "nom can't show this prompt") catch return, .none);
            return;
        };
        const shown = if (p.block_id) |b| self.shownHost() == h and (if (self.here()) |at| at.win.block(b) != null else false) else true;
        if (prompts.turnedAway(.{ .shown = shown, .prompted = self.prompt != null, .boxed = self.boxOpen() }, h.link.api_revision)) |why| {
            defer p.destroy(self.alloc);
            _ = h.call("client.reply", prompts.refuse(fba.allocator(), p.call_id, why[0], why[1]) catch return, .none);
            return;
        }
        self.prompt = .{ .host = h.handle, .gen = h.link.up_gen, .p = p, .due = if (p.timeout_ms > 0) self.clock() + p.timeout_ms else 0 };
        if (!self.claim.active) self.claim.next_activation = .prompt;
        self.promptTick();
        const chip = p.heading(self.keymap.serverTitle(p.action));
        const opts: palette.Opts = .{ .value = p.value, .placeholder = p.placeholder, .sticky = true, .box = .{ .input = p.confirm }, .multiple = p.multiple, .allow_other = p.allow_other, .confirm = p.confirm };
        if (!p.pick) return self.palette.openText(.prompt, chip, opts);
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const list = a.alloc(palette.Item, p.items.len) catch return;
        const marks = a.alloc(bool, p.items.len) catch return;
        for (p.items, list, marks) |it, *row, *mark| {
            row.* = .{ .title = it.title, .detail = it.subtitle, .chord = it.detail, .icon = it.icon };
            mark.* = it.selected;
        }
        var pick = opts;
        if (p.multiple) pick.ticked = marks;
        self.palette.openList(.prompt, chip, list, &.{}, pick);
    }

    /// Drops the prompt once its time is up, else sets the one timeout for
    /// then. The timeout calls it; so can a test that steps its own clock.
    pub fn promptTick(self: *Window) void {
        g.stopSource(&self.prompt_timer);
        const due = (self.prompt orelse return).due;
        if (due == 0) return;
        const now = self.clock();
        if (now >= due) return self.dropPrompt();
        self.prompt_timer = c.g_timeout_add(@intCast(@min(due - now, std.math.maxInt(u31))), &promptTimer, self);
    }

    fn promptTimer(data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Window = @ptrCast(@alignCast(data));
        self.prompt_timer = 0;
        self.promptTick();
        return 0;
    }

    /// Takes the prompt off the window: its timeout stops, and the next
    /// activation is the person's.
    fn endPrompt(self: *Window) ?OpenPrompt {
        const op = self.prompt orelse return null;
        self.prompt = null;
        g.stopSource(&self.prompt_timer);
        self.claim.next_activation = .person;
        return op;
    }

    fn promptAnswer(self: *Window, result: []const u8) void {
        const op = self.endPrompt() orelse return;
        defer op.p.destroy(self.alloc);
        const h = self.store.host(op.host) orelse return;
        const text = prompts.reply(self.alloc, op.p.call_id, result) catch return;
        defer self.alloc.free(text);
        _ = h.call("client.reply", text, .none);
    }

    fn promptChosen(self: *Window, index: usize) void {
        const op = self.prompt orelse return;
        if (index >= op.p.items.len) return;
        const r = prompts.idsResult(self.alloc, &.{op.p.items[index].id}) catch return;
        defer self.alloc.free(r);
        self.promptAnswer(r);
    }

    fn promptEnded(self: *Window, h: *store_mod.Host, payload: []const u8) void {
        const op = self.prompt orelse return;
        var buf: [1024]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&buf);
        const id = prompts.callId(fba.allocator(), payload) orelse return;
        if (op.host == h.handle and std.mem.eql(u8, id, op.p.call_id)) self.dropPrompt();
    }

    fn settlePrompt(self: *Window) void {
        const op = self.prompt orelse return;
        const h = self.store.host(op.host) orelse return self.dropPrompt();
        if (!h.isUp() or h.link.up_gen != op.gen) self.dropPrompt();
    }

    fn dropPrompt(self: *Window) void {
        const op = self.endPrompt() orelse return;
        op.p.destroy(self.alloc);
        if (self.palette.asking == .prompt) self.palette.close();
    }

    fn performRequested(self: *Window, h: *store_mod.Host, payload: []const u8) void {
        const p = api.parse(prompts.Perform, self.scripts_arena.allocator(), payload) catch return;
        self.scripts.append(self.alloc, .{ .host = h.handle, .asked = .{ .perform = p } }) catch return;
    }

    fn runScripts(self: *Window) void {
        while (self.scripts.items.len > 0) {
            const script = &self.scripts.items[0];
            const h = self.store.host(script.host);
            const up = h != null and h.?.isUp();
            const ready = if (up) self.scriptReady(script) else .yes;
            if (ready == .waits) return;
            const next = self.scripts.orderedRemove(0);
            if (!up) continue;
            if (self.scriptCalls(null) == .answered) self.script_sent = .{ .from_ns = self.store.now() };
            switch (next.asked) {
                .perform => |p| {
                    self.answerPerform(h.?, p, ready == .stuck);
                    if (p.block_id != null) self.script_sent.named = true;
                },
                .queued => |q| self.runQueued(h.?, q.act, q.boxed),
            }
            self.script_sent.to_ns = self.store.now();
            if (next.reads() == .send_key and self.scripts.items.len > 0) {
                const after = &self.scripts.items[0];
                if (after.asked == .queued and after.asked.queued.follows) after.view = next.view;
            }
        }
        _ = self.scripts_arena.reset(.free_all);
    }

    fn scriptReady(self: *Window, script: *Script) enum { yes, waits, stuck } {
        if (script.view) |asked| {
            if (self.shownHost()) |h| if (h.pending.contains(asked)) return .waits;
        } else {
            if (script.reads() == null) return .yes;
            switch (self.scriptCalls(script)) {
                .answered => {},
                .asked => return .waits,
                .behind_lua => return .stuck,
            }
        }
        self.showChanges();
        if (self.goesToSession()) return .waits;
        if (script.view != null) return .yes;
        const h = self.shownHost() orelse return .yes;
        const s = self.place.session orelse return .yes;
        script.view = h.callWith("session.view", .{ .session_id = s }, .{ .view = s }) orelse return .yes;
        return .waits;
    }

    fn goesToSession(self: *const Window) bool {
        const f = self.follow orelse return false;
        const s = f.session orelse return false;
        const h = self.store.host(f.host) orelse return false;
        return !f.left and h.session(s) != null and !self.place.isShown(h.key, s);
    }

    fn scriptCalls(self: *const Window, next: ?*const Script) enum { answered, asked, behind_lua } {
        const h = self.shownHost() orelse return .answered;
        var asked = false;
        var it = h.pending.valueIterator();
        while (it.next()) |p| if (p.sent_ns >= self.script_sent.from_ns and p.sent_ns <= self.script_sent.to_ns and !std.mem.eql(u8, p.method.text(), "block.event")) {
            if (p.counted or (next != null and next.?.asked == .queued)) {
                asked = true;
            } else if (actions.unsettles(p.method.text(), self.script_sent.named, if (next) |s| s.reads() else null)) return .behind_lua;
        };
        return if (asked) .asked else .answered;
    }

    fn answerPerform(self: *Window, h: *store_mod.Host, p: prompts.Perform, stuck: bool) void {
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const a = arena.allocator();
        const refused: ?[2][]const u8 = if (stuck) .{ "refused", "the action before it waits for a running init.lua function to end; a rex.action can queue both with rex.client.queue" } else self.perform(h, p, a);
        const text = if (refused) |why| prompts.refuse(a, p.call_id, why[0], why[1]) else prompts.reply(a, p.call_id, "null");
        _ = h.call("client.reply", text catch return, .none);
    }

    pub fn perform(self: *Window, h: *store_mod.Host, p: prompts.Perform, a: std.mem.Allocator) ?[2][]const u8 {
        if (std.mem.eql(u8, p.action, prompts.open_url)) return self.openRequested(h, p, a);
        var r = prompts.resolve(p.action, prompts.Args.of(p.args)) orelse return .{ "not_supported", "nom has no such action" };
        const fits = actions.under(self.cfg.config.sidebar.layout, r.action);
        r.action = fits orelse r.action;
        if (prompts.refusal(r, self.cfg.config.remote_control)) |why| return .{ "refused", why };
        if (fits == null) return .{ "refused", "this window's toolbar is above" };
        // Go to Session finds its session on any host; Next and Previous
        // Session, Close Window and the sidebar's, as the window's own
        // actions, act whatever it shows.
        if (r.action == .session_select) {
            const s = api.SessionId.parse(r.session_id.?) catch return .{ "refused", "no such session" };
            if (self.holder(s) == null) return .{ "refused", "no such session" };
        } else if (r.action == .host_switch or r.action == .host_disconnect or r.action == .host_connect) {
            const name = r.host.?;
            if (hosts.named(self.store, name) == null) return .{ "not_found", std.fmt.allocPrint(a, "no host {s}", .{name}) catch "no such host" };
        } else if (switch (r.action) {
            .sidebar_toggle, .toolbar_layout_toggle, .fullscreen_toggle, .window_close, .session_next, .session_previous, .activity_toggle, .activity_by_priority, .activity_by_session => false,
            else => true,
        }) {
            if (self.shownHost() != h) return .{ "refused", "this window shows another host" };
            if (p.session_id) |s| if (self.place.session == null or !self.place.session.?.eql(s))
                return .{ "refused", std.fmt.allocPrint(a, "{f} isn't shown in this window", .{s}) catch "" };
            if (p.block_id) |b| {
                const at = self.here() orelse return .{ "refused", "no tab is shown" };
                if (at.win.block(b) == null) return .{ "refused", std.fmt.allocPrint(a, "{f} isn't shown in this window", .{b}) catch "" };
            }
        }
        if (self.keymap.unknownMode(r)) return .{ "refused", if (r.name) |name| std.fmt.allocPrint(a, "the keymap has no mode named {s}", .{name}) catch "" else "Enter Mode needs a mode's name" };
        var remote = r;
        remote.remote = true;
        remote.block = p.block_id;
        self.run(remote);
        return null;
    }

    fn openRequested(self: *Window, h: *store_mod.Host, p: prompts.Perform, a: std.mem.Allocator) ?[2][]const u8 {
        const opening = links.opening(a, p.args orelse .null, .{
            .remote_control = self.cfg.config.remote_control,
            .in_front = self.windowActive(),
            .session = p.session_id,
            .block = p.block_id,
            .terminal = p.session_id != null and p.block_id != null and h.hasTerminalCreator(p.session_id.?, p.block_id.?),
            .block_local = if (p.session_id != null and p.block_id != null) self.blockIsLocal(p.session_id.?, p.block_id.?) else null,
            .host_local = h.dialTry() == .unix,
            .shown = self.forwardSession(h),
            .first = if (h.sessions.items.len > 0) h.sessions.items[0].id else null,
            .host_name = hosts.shownName(h),
            .open_apps = self.cfg.config.links.open_apps,
            .trusted = self.choices.trusted.items,
        });
        log.line(.main, "link", "rex-open={t}", .{opening});
        switch (opening) {
            .refuse => |why| return .{ "refused", why },
            .never => |toast| {
                self.toasts.show(toast);
                return .{ "refused", toast.body };
            },
            .open => |url| self.openLink(url),
            .ask => |url| self.askLink(url),
            .forward => |f| self.forwardLink(h, f.session, f.url),
            .sign_in => |f| self.startForward(.{ .host = h.key orelse return null, .session = f.session, .target = f.target, .url = f.url, .bind = forwards.signInBind(f.to.host), .sign_in = .{ .block = p.block_id, .seen = f.to.address.len > 0 } }),
            .download => |d| self.startDownload(h, d.session, d.block, d.url),
        }
        return null;
    }

    pub fn runNamed(self: *Window, name: []const u8, args: prompts.Args, raw: ?std.json.Value, origin: []const u8) void {
        if (prompts.resolve(name, args)) |r| return self.run(r);
        const h = self.shownHost() orelse self.store.ownHost() orelse return;
        const s = self.place.session;
        var arena = std.heap.ArenaAllocator.init(self.alloc);
        defer arena.deinit();
        const servers = self.store.servers(arena.allocator(), h) catch return;
        const session = if (s) |id| if (h.session(id)) |held| held.label else "" else "";
        const call = ActionCall.init(self.alloc, session, self.keymap.serverTitle(name)) catch return;
        const owner = self.wait(.{ .action = call }) orelse return call.deinit(self.alloc);
        if (h.callWith("client.action", .{ .action = name, .args = raw, .origin = origin, .session_id = s, .block_id = if (s != null) self.tabs.focused else null, .servers = if (servers.len > 0) servers else null }, .{ .reply = .{ .owner = owner } }) == null) self.unwait(owner);
    }

    pub fn queued(self: *Window, h: *store_mod.Host, text: []const u8) void {
        const boxed = self.boxOpen();
        const a = self.scripts_arena.allocator();
        for (prompts.queue(a, text), 0..) |act, i| self.scripts.append(self.alloc, .{ .host = h.handle, .asked = .{ .queued = .{ .act = act, .boxed = boxed, .follows = i > 0 } } }) catch return;
        self.runScripts();
    }

    fn runQueued(self: *Window, h: *store_mod.Host, act: prompts.Queued, boxed: bool) void {
        var r = prompts.resolve(act.name, act.args) orelse return;
        if (boxed and prompts.refusal(r, true) != null) return;
        self.queueing = boxed;
        defer self.queueing = false;
        r.remote = boxed;
        r.theirs = h != self.store.ownHost();
        self.run(r);
    }

    /// Holds the shown host's keymap; a new keymap, or another host shown,
    /// ends the sequence and leaves every mode.
    fn syncKeymap(self: *Window) void {
        const h = self.shownHost() orelse self.store.ownHost() orelse return;
        if (self.keymap_from != null and self.keymap_from != h.handle) self.presses.reset();
        if (h.keymap_text.len == 0 or (self.keymap_from == h.handle and self.keymap_gen == h.keymap_gen)) return;
        var km = keymap.Keymap.parse(self.alloc, h.keymap_text) catch return;
        if (h != self.store.ownHost()) shortcuts_mod.markTheirs(&km, self.shortcuts.entries);
        self.presses.reset();
        self.keymap.deinit();
        self.keymap = km;
        self.keymap_from = h.handle;
        self.keymap_gen = h.keymap_gen;
        self.showInitProblems(h);
    }
};
