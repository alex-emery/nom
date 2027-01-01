//! The desk's actions: each one's rex name, title and chords, the tab, session and pane menus, and the pane header's buttons.
const std = @import("std");
const api = @import("../rex/api.zig");
const Flavor = @import("../rex/audio.zig").Flavor;
const ToolbarLayout = @import("config.zig").ToolbarLayout;

pub const Action = enum {
    palette_toggle,
    sidebar_toggle,
    toolbar_reveal,
    toolbar_layout_toggle,
    fullscreen_toggle,
    session_new,
    session_switch,
    session_next,
    session_previous,
    session_rename,
    session_close,
    session_new_on_host,
    host_switch,
    host_add,
    host_remove,
    host_disconnect,
    host_connect,
    host_edit,
    microphone,
    speaker,
    session_collapse,
    session_expand,
    session_collapse_others,
    session_select,
    session_refresh,
    undo_close,
    tab_new,
    tab_close,
    tab_close_others,
    tab_rename,
    tab_next,
    tab_previous,
    tab_goto,
    tab_move_backward,
    tab_move_forward,
    tab_mute,
    tab_unread,
    split_left,
    split_right,
    split_up,
    split_down,
    split_auto,
    balance,
    resize,
    focus_left,
    focus_right,
    focus_up,
    focus_down,
    focus_next,
    focus_previous,
    navigate_back,
    navigate_forward,
    move_left,
    move_right,
    move_up,
    move_down,
    float,
    new_floating,
    minimize_floating,
    minimize_all_floating,
    zoom,
    close_any,
    window_close,
    close,
    close_others,
    rename,
    move_to_tab,
    move_to_new_tab,
    go_to_directory,
    go_to,
    view_activity,
    copy,
    paste,
    select_all,
    copy_mode_enter,
    copy_mode_exit,
    copy_mode_move,
    copy_mode_select,
    copy_mode_swap_ends,
    copy_mode_yank,
    copy_mode_copy_to_line_end,
    copy_mode_search,
    copy_mode_search_again,
    copy_mode_find,
    copy_mode_find_again,
    copy_mode_count,
    insert_path,
    insert_photo,
    insert_file,
    quick_look,
    copy_id,
    prompt_previous,
    prompt_next,
    page_up,
    page_down,
    find_open,
    find_next,
    find_previous,
    send_key,
    forward_port,
    filter_focus,
    activity_toggle,
    activity_by_priority,
    activity_by_session,
    font_increase,
    font_decrease,
    font_reset,
    pane_stats_toggle,
    pane_stats_check,
    pane_header_reveal,
    notice_dismiss,
    notice_details,
    config_reload,
    config_copy_path,
    version_copy,
    debug_copy,
    diagnostics,
    settings,
    agents_setup,
    shortcuts_edit,
    theme_change,
    theme_import,
    appearance_switch,
    mode_enter,
    mode_exit,
    mode_exit_all,
};

pub const Need = enum {
    always,
    /// Some host up, not only the shown one: Go to Tab and Change Session
    /// reach every host's sessions.
    any_host,
    host,
    session,
    pane,
    terminal_creator,
    /// The focused pane's screen on show, its host up or not: an action
    /// that reads only that screen or the local clipboard runs while the
    /// host is down, the pane keeping its screen then.
    screen,
    floating,
    mode,
    /// The focused pane's find bar is open, its host up or not: Find
    /// Previous steps its matches then, and Go to Directory has the chord
    /// otherwise.
    finding,
    terminal_creator_unfinding,
    /// A pane in a tab of more than one, floating layers counted: Move Pane
    /// to New Tab, which Rex.app offers once the tab is split.
    split,

    /// Whether the palette lists the action: Rex.app leaves one that needs a
    /// split tab out until the tab is split, and lists the rest always.
    pub fn listed(self: Need, ctx: Ctx) bool {
        return self != .split or self.holds(ctx);
    }

    pub fn fits(self: Need, ctx: Ctx) bool {
        return switch (self) {
            .terminal_creator, .terminal_creator_unfinding => !ctx.otherCreator(),
            else => true,
        };
    }

    /// Whether the action reads only the focused pane's screen, so run
    /// takes it without the host's link.
    pub fn onScreen(self: Need) bool {
        return self == .screen or self == .finding;
    }

    pub fn holds(self: Need, ctx: Ctx) bool {
        const pane = ctx.host_up and ctx.session and ctx.focused_creator != null;
        return switch (self) {
            .always => true,
            .any_host => ctx.host_up or ctx.other_host_up,
            .host => ctx.host_up,
            .session => ctx.host_up and ctx.session,
            .pane => pane,
            .terminal_creator => pane and !ctx.otherCreator(),
            .screen => ctx.screen,
            .floating => pane and ctx.floating,
            .mode => ctx.modes > 0,
            .finding => ctx.screen and ctx.finding,
            .terminal_creator_unfinding => pane and !ctx.otherCreator() and !ctx.finding,
            .split => pane and ctx.panes > 1,
        };
    }
};

/// What the window shows at a key press, as availability reads it: the
/// shown host up, another host up, a session shown, the focused block's
/// creator (null with no pane focused), the focused pane's screen, a
/// floating layer in the shown tab, and how many modes are active.
pub const Ctx = struct {
    host_up: bool = false,
    other_host_up: bool = false,
    session: bool = false,
    focused_creator: ?[]const u8 = null,
    /// The focused pane's terminal on screen, kept while its host is down.
    screen: bool = false,
    floating: bool = false,
    modes: u8 = 0,
    finding: bool = false,
    /// The blocks of the shown tab, in every layer.
    panes: u16 = 0,
    theirs: bool = false,

    fn otherCreator(self: Ctx) bool {
        return if (self.focused_creator) |creator| !std.mem.eql(u8, creator, api.terminal_creator) else false;
    }
};

pub fn movesOn(action: Action) bool {
    return switch (action) {
        .session_next, .session_previous, .session_select, .tab_next, .tab_previous, .minimize_floating, .minimize_all_floating => true,
        .split_left, .split_right, .split_up, .split_down, .split_auto, .new_floating, .focus_left, .focus_right, .focus_up, .focus_down, .focus_next, .focus_previous => true,
        else => false,
    };
}

pub const Spec = struct {
    action: Action,
    name: []const u8,
    title: []const u8,
    chords: []const []const u8 = &.{},
    asks: bool = false,
    needs: Need = .always,
    repeats: bool = false,
    description: []const u8 = "",
    category: []const u8 = "",
    keywords: []const u8 = "",
    /// Opens a list to pick from: the palette marks its row with ›.
    opens: bool = false,
    /// Left out of the palette: Enter Mode, until the palette can ask which
    /// mode, Resize Pane, which takes a direction, and
    /// copy mode's own keys, which mean something only inside it.
    hidden: bool = false,
};

pub const table = [_]Spec{
    .{ .action = .palette_toggle, .name = "client.palette.toggle", .title = "Command Palette…", .category = "App", .keywords = "command palette search commands actions", .chords = &.{"ctrl+shift+p"} },
    .{ .action = .sidebar_toggle, .name = "client.sidebar.toggle", .title = "Toggle Sidebar", .category = "View", .keywords = "sidebar collapse expand fold hide show tabs", .chords = &.{"ctrl+shift+/"} },
    .{ .action = .toolbar_reveal, .name = "client.toolbar.reveal", .title = "Reveal Toolbar", .category = "View", .keywords = "toolbar reveal show title row header hidden hover tab bar" },
    .{ .action = .toolbar_layout_toggle, .name = "client.tab_style.toggle", .title = "Toggle Toolbar Layout", .category = "View", .keywords = "toolbar layout tab style orientation sidebar horizontal vertical view", .chords = &.{"ctrl+shift+alt+s"} },
    .{ .action = .fullscreen_toggle, .name = "client.window.fullscreen.toggle", .title = "Toggle Full Screen", .category = "Window", .keywords = "full screen fullscreen enter exit window", .chords = &.{"f11"} },
    .{ .action = .session_new, .name = "session.new", .title = "New Session", .category = "Session", .keywords = "create session add", .chords = &.{"ctrl+shift+n"}, .needs = .host },
    .{ .action = .session_switch, .name = "session.switch", .title = "Change Session…", .category = "Session", .keywords = "session switch jump go", .opens = true, .chords = &.{"ctrl+shift+k"}, .asks = true, .needs = .any_host },
    .{ .action = .session_next, .name = "session.next", .title = "Next Session", .category = "Session", .keywords = "cycle session forward", .needs = .host },
    .{ .action = .session_previous, .name = "session.previous", .title = "Previous Session", .category = "Session", .keywords = "cycle session back", .needs = .host },
    .{ .action = .session_rename, .name = "session.rename", .title = "Rename Session", .category = "Session", .keywords = "rename session name title", .asks = true, .needs = .session },
    .{ .action = .session_close, .name = "session.close", .title = "Close Session", .category = "Session", .keywords = "close kill destroy delete session", .needs = .session },
    .{ .action = .session_new_on_host, .name = "session.new.on_host", .title = "New Session on Host…", .category = "Session", .keywords = "create session add host remote server machine choose", .opens = true, .chords = &.{"ctrl+shift+alt+n"}, .asks = true, .needs = .host },
    .{ .action = .session_collapse, .name = "session.collapse", .title = "Collapse Session", .category = "Session", .keywords = "collapse fold hide session sidebar tabs", .needs = .session },
    .{ .action = .session_expand, .name = "session.expand", .title = "Expand Session", .category = "Session", .keywords = "expand unfold show open session sidebar tabs", .needs = .session },
    .{ .action = .session_collapse_others, .name = "session.collapse_others", .title = "Collapse Other Sessions", .category = "Session", .keywords = "collapse fold hide other all sessions sidebar focus", .needs = .session },
    .{ .action = .session_select, .name = "session.select", .title = "Go to Session", .category = "Session", .keywords = "session select show jump go identifier id", .opens = true, .asks = true, .needs = .host },
    .{ .action = .session_refresh, .name = "session.refresh", .title = "Refresh Sessions", .category = "Session", .keywords = "reload sync sessions", .chords = &.{"ctrl+shift+r"}, .needs = .host },
    .{ .action = .undo_close, .name = "session.undo_close", .title = "Undo Close", .description = "Reopens the pane you closed most recently. Repeat to reopen the one before.", .category = "Session", .keywords = "undo close reopen restore closed pane split tab", .chords = &.{"ctrl+shift+alt+t"}, .needs = .any_host },
    .{ .action = .tab_new, .name = "client.tab.new", .title = "New Tab", .category = "Tab", .keywords = "create tab window add", .chords = &.{"ctrl+shift+t"}, .needs = .session },
    .{ .action = .tab_close, .name = "client.tab.close", .title = "Close Tab", .category = "Tab", .keywords = "close tab window", .chords = &.{"ctrl+shift+alt+w"}, .needs = .session },
    .{ .action = .tab_close_others, .name = "client.tab.close_others", .title = "Close Other Tabs", .category = "Tab", .keywords = "close other tabs windows kill only keep", .needs = .session },
    .{ .action = .tab_rename, .name = "client.tab.rename", .title = "Rename Tab", .category = "Tab", .keywords = "rename tab window name title", .asks = true, .needs = .session },
    .{ .action = .tab_next, .name = "client.tab.next", .title = "Show Next Tab", .category = "Tab", .keywords = "cycle tab window forward", .chords = &.{"ctrl+tab"}, .needs = .session, .repeats = true },
    .{ .action = .tab_previous, .name = "client.tab.previous", .title = "Show Previous Tab", .category = "Tab", .keywords = "cycle tab window back", .chords = &.{"ctrl+shift+tab"}, .needs = .session, .repeats = true },
    .{ .action = .tab_goto, .name = "client.tab.goto", .title = "Go to Tab", .category = "Tab", .keywords = "tab window select number index jump go", .opens = true, .chords = &.{ "alt+[Digit1]", "alt+[Digit2]", "alt+[Digit3]", "alt+[Digit4]", "alt+[Digit5]", "alt+[Digit6]", "alt+[Digit7]", "alt+[Digit8]", "alt+[Digit9]" }, .asks = true, .needs = .any_host },
    .{ .action = .tab_move_backward, .name = "client.tab.move.backward", .title = "Move Tab Backward", .category = "Tab", .keywords = "move tab window reorder left up earlier", .chords = &.{"ctrl+shift+pageup"}, .needs = .session, .repeats = true },
    .{ .action = .tab_move_forward, .name = "client.tab.move.forward", .title = "Move Tab Forward", .category = "Tab", .keywords = "move tab window reorder right down later", .chords = &.{"ctrl+shift+pagedown"}, .needs = .session, .repeats = true },
    .{ .action = .tab_mute, .name = "client.tab.mute", .title = "Mute Tab", .category = "Tab", .keywords = "mute unmute silence quiet tab sound notification alert badge", .needs = .session },
    .{ .action = .tab_unread, .name = "client.tab.unread", .title = "Mark as Unread", .category = "Tab", .keywords = "mark unread read tab pane later remind come back dot flag inbox", .chords = &.{"ctrl+shift+alt+u"}, .needs = .session },
    .{ .action = .split_left, .name = "pane.split.left", .title = "Split Pane Left", .category = "Pane", .keywords = "pane split terminal divide new left", .needs = .pane },
    .{ .action = .split_right, .name = "pane.split.right", .title = "Split Pane Right", .category = "Pane", .keywords = "pane split terminal divide new right", .chords = &.{"ctrl+shift+d"}, .needs = .pane },
    .{ .action = .split_up, .name = "pane.split.up", .title = "Split Pane Up", .category = "Pane", .keywords = "pane split terminal divide new above up", .needs = .pane },
    .{ .action = .split_down, .name = "pane.split.down", .title = "Split Pane Down", .category = "Pane", .keywords = "pane split terminal divide new below down", .chords = &.{"ctrl+shift+alt+d"}, .needs = .pane },
    .{ .action = .split_auto, .name = "pane.split.auto", .title = "Split Pane Best Fit", .category = "Pane", .keywords = "pane split terminal divide new automatic best fit", .chords = &.{ "alt+enter", "ctrl+shift+enter" }, .needs = .pane },
    .{ .action = .balance, .name = "pane.balance", .title = "Balance Splits", .category = "Pane", .keywords = "pane split balance equalize equalise evenly distribute resize layout", .needs = .session },
    .{ .action = .resize, .name = "pane.resize", .title = "Resize Pane", .category = "Pane", .keywords = "pane resize grow shrink divider wider narrower taller shorter", .needs = .pane, .repeats = true, .hidden = true },
    .{ .action = .focus_left, .name = "pane.focus.left", .title = "Focus Pane Left", .category = "Pane", .keywords = "pane focus navigate left", .chords = &.{ "alt+h", "ctrl+alt+left" }, .needs = .pane, .repeats = true },
    .{ .action = .focus_right, .name = "pane.focus.right", .title = "Focus Pane Right", .category = "Pane", .keywords = "pane focus navigate right", .chords = &.{ "alt+l", "ctrl+alt+right" }, .needs = .pane, .repeats = true },
    .{ .action = .focus_up, .name = "pane.focus.up", .title = "Focus Pane Up", .category = "Pane", .keywords = "pane focus navigate up above", .chords = &.{ "alt+k", "ctrl+alt+up" }, .needs = .pane, .repeats = true },
    .{ .action = .focus_down, .name = "pane.focus.down", .title = "Focus Pane Down", .category = "Pane", .keywords = "pane focus navigate down below", .chords = &.{ "alt+j", "ctrl+alt+down" }, .needs = .pane, .repeats = true },
    .{ .action = .focus_next, .name = "pane.focus_next", .title = "Focus Next Pane", .category = "Pane", .keywords = "pane focus next forward", .chords = &.{"ctrl+shift+]"}, .needs = .pane, .repeats = true },
    .{ .action = .focus_previous, .name = "pane.focus_previous", .title = "Focus Previous Pane", .category = "Pane", .keywords = "pane focus previous back", .chords = &.{"ctrl+shift+["}, .needs = .pane, .repeats = true },
    .{ .action = .navigate_back, .name = "client.navigate.back", .title = "Navigate Back", .description = "Goes back to the pane you were in before this one, in any tab or session. Repeat to keep going back.", .category = "Pane", .keywords = "navigate back history browser previous next pane tab session", .chords = &.{"ctrl+shift+alt+["}, .needs = .host, .repeats = true },
    .{ .action = .navigate_forward, .name = "client.navigate.forward", .title = "Navigate Forward", .description = "Returns to the pane that Navigate Back left. Repeat to go forward again.", .category = "Pane", .keywords = "navigate forward history browser previous next pane tab session", .chords = &.{"ctrl+shift+alt+]"}, .needs = .host, .repeats = true },
    .{ .action = .move_left, .name = "pane.move.left", .title = "Move Pane Left", .category = "Pane", .keywords = "pane move swap rearrange left", .chords = &.{ "alt+shift+h", "ctrl+shift+alt+left" }, .needs = .pane, .repeats = true },
    .{ .action = .move_right, .name = "pane.move.right", .title = "Move Pane Right", .category = "Pane", .keywords = "pane move swap rearrange right", .chords = &.{ "alt+shift+l", "ctrl+shift+alt+right" }, .needs = .pane, .repeats = true },
    .{ .action = .move_up, .name = "pane.move.up", .title = "Move Pane Up", .category = "Pane", .keywords = "pane move swap rearrange up above", .chords = &.{ "alt+shift+k", "ctrl+shift+alt+up" }, .needs = .pane, .repeats = true },
    .{ .action = .move_down, .name = "pane.move.down", .title = "Move Pane Down", .category = "Pane", .keywords = "pane move swap rearrange down below", .chords = &.{ "alt+shift+j", "ctrl+shift+alt+down" }, .needs = .pane, .repeats = true },
    .{ .action = .float, .name = "pane.float", .title = "Float Pane", .category = "Pane", .keywords = "pane float floating window dock undock detach overlay pop out tile", .chords = &.{"ctrl+alt+enter"}, .needs = .pane },
    .{ .action = .new_floating, .name = "pane.new_floating", .title = "New Floating Pane", .category = "Pane", .keywords = "pane new create open float floating window terminal overlay popup scratchpad", .needs = .session },
    .{ .action = .minimize_floating, .name = "pane.minimize_floating", .title = "Minimize Floating Window", .category = "Pane", .keywords = "pane floating window hide show toggle minimize minimise restore taskbar capsule stash scratchpad", .chords = &.{"ctrl+shift+alt+m"}, .needs = .floating },
    .{ .action = .minimize_all_floating, .name = "pane.minimize_all_floating", .title = "Minimize All Floating Windows", .category = "Pane", .keywords = "pane floating windows all hide show toggle minimize minimise restore taskbar capsule stash scratchpad", .needs = .floating },
    .{ .action = .zoom, .name = "pane.zoom", .title = "Zoom Pane", .category = "Pane", .keywords = "pane zoom maximize restore terminal", .chords = &.{ "alt+z", "ctrl+shift+alt+enter" }, .needs = .pane },
    .{ .action = .close_any, .name = "client.close", .title = "Close", .description = "Closes the focused pane, else the selected tab, else the window.", .category = "Window", .keywords = "close pane tab window focused", .chords = &.{"ctrl+shift+w"} },
    .{ .action = .window_close, .name = "client.window.close", .title = "Close Window", .category = "Window", .keywords = "close workspace window" },
    .{ .action = .close, .name = "pane.close", .title = "Close Pane", .category = "Pane", .keywords = "pane close remove terminal", .chords = &.{"ctrl+shift+w"}, .needs = .pane },
    .{ .action = .close_others, .name = "pane.close_others", .title = "Close Other Panes", .category = "Pane", .keywords = "close other panes kill only keep focused", .needs = .pane },
    .{ .action = .rename, .name = "pane.rename", .title = "Rename Pane", .category = "Pane", .keywords = "rename pane block name title label", .asks = true, .needs = .pane },
    .{ .action = .copy, .name = "pane.copy", .title = "Copy from Pane", .description = "Copies the focused terminal's selection to the clipboard.", .category = "Pane", .keywords = "copy selection clipboard text terminal", .chords = &.{"ctrl+shift+c"}, .needs = .screen },
    .{ .action = .paste, .name = "pane.paste", .title = "Paste into Pane", .description = "Pastes the clipboard into the focused terminal.", .category = "Pane", .keywords = "paste clipboard insert text terminal", .chords = &.{"ctrl+shift+v"}, .needs = .pane },
    .{ .action = .select_all, .name = "pane.select_all", .title = "Select All in Pane", .description = "Selects everything in the focused terminal, including its scrollback.", .category = "Pane", .keywords = "select all selection text terminal scrollback", .needs = .screen },
    .{ .action = .copy_mode_enter, .name = "pane.copy_mode.enter", .title = "Enter Copy Mode", .description = "Moves through the focused terminal's scrollback and selects text with the keyboard.", .category = "Pane", .keywords = "copy mode vim vi tmux keyboard select scrollback visual yank cursor", .chords = &.{"ctrl+shift+alt+c"}, .needs = .screen },
    .{ .action = .copy_mode_exit, .name = "pane.copy_mode.exit", .title = "Exit Copy Mode", .description = "Leaves copy mode and scrolls the terminal back to where it was.", .category = "Pane", .keywords = "copy mode leave cancel quit escape", .needs = .screen },
    .{ .action = .copy_mode_move, .name = "pane.copy_mode.move", .title = "Move Copy Mode Cursor", .description = "Moves copy mode's cursor by a character, word, line, screen, or paragraph, or scrolls the view a row.", .category = "Pane", .keywords = "copy mode cursor motion word line page scroll history paragraph", .hidden = true },
    .{ .action = .copy_mode_select, .name = "pane.copy_mode.select", .title = "Select in Copy Mode", .description = "Starts or ends a character, line, or block selection at copy mode's cursor.", .category = "Pane", .keywords = "copy mode visual selection character line block rectangle", .hidden = true },
    .{ .action = .copy_mode_swap_ends, .name = "pane.copy_mode.swap_ends", .title = "Swap Copy Mode Selection Ends", .description = "Moves copy mode's cursor to the other end of the selection.", .category = "Pane", .keywords = "copy mode selection other end anchor swap", .hidden = true },
    .{ .action = .copy_mode_yank, .name = "pane.copy_mode.yank", .title = "Yank Copy Mode Selection", .description = "Copies copy mode's selection to the clipboard and leaves copy mode.", .category = "Pane", .keywords = "copy mode yank selection clipboard", .hidden = true },
    .{ .action = .copy_mode_copy_to_line_end, .name = "pane.copy_mode.copy_to_line_end", .title = "Yank to End of Line in Copy Mode", .description = "Copies from copy mode's cursor to the end of its line and leaves copy mode.", .category = "Pane", .keywords = "copy mode yank end of line clipboard", .hidden = true },
    .{ .action = .copy_mode_search, .name = "pane.copy_mode.search", .title = "Search in Copy Mode", .description = "Searches the scrollback from copy mode's cursor.", .category = "Pane", .keywords = "copy mode search find forward backward", .hidden = true },
    .{ .action = .copy_mode_search_again, .name = "pane.copy_mode.search_again", .title = "Repeat Copy Mode Search", .description = "Moves copy mode's cursor to the next or previous match of the last search.", .category = "Pane", .keywords = "copy mode search next previous match repeat", .hidden = true },
    .{ .action = .copy_mode_find, .name = "pane.copy_mode.find", .title = "Find Character in Copy Mode", .description = "Moves copy mode's cursor to the character typed next, in the cursor's line.", .category = "Pane", .keywords = "copy mode find character line till jump", .hidden = true },
    .{ .action = .copy_mode_find_again, .name = "pane.copy_mode.find_again", .title = "Repeat Copy Mode Character Find", .description = "Repeats the last character search in the cursor's line.", .category = "Pane", .keywords = "copy mode find character repeat reverse", .hidden = true },
    .{ .action = .copy_mode_count, .name = "pane.copy_mode.count", .title = "Type Copy Mode Count", .description = "Adds a digit to the count that repeats copy mode's next motion.", .category = "Pane", .keywords = "copy mode count repeat number prefix", .hidden = true },
    .{ .action = .insert_path, .name = "pane.insert_path", .title = "Insert Path…", .category = "Pane", .keywords = "insert path file folder directory cursor type paste complete browse", .chords = &.{"ctrl+shift+i"}, .asks = true, .needs = .terminal_creator },
    .{ .action = .insert_photo, .name = "pane.insert_photo", .title = "Insert Photo…", .description = "Sends photos from your library to the terminal and types their paths.", .category = "Pane", .keywords = "insert photo image picture library screenshot upload attach send path", .asks = true, .needs = .terminal_creator },
    .{ .action = .insert_file, .name = "pane.insert_file", .title = "Insert File…", .description = "Sends files from this device to the terminal and types their paths.", .category = "Pane", .keywords = "insert file document files finder upload attach send path", .asks = true, .needs = .terminal_creator },
    .{ .action = .quick_look, .name = "client.quick_look", .title = "Preview File", .description = "Shows the file under the pointer.", .category = "Pane", .keywords = "preview quick look file folder image view show pointer", .chords = &.{"ctrl+shift+y"}, .needs = .pane },
    .{ .action = .copy_id, .name = "pane.copy_id", .title = "Copy Block ID", .description = "Copies the focused block's ID to the clipboard.", .category = "Pane", .keywords = "pane block id identifier copy clipboard target agent capture", .needs = .screen },
    .{ .action = .prompt_previous, .name = "client.prompt.previous", .title = "Jump to Previous Prompt", .category = "Pane", .keywords = "jump scroll previous prompt command mark shell integration up back history", .chords = &.{"ctrl+shift+up"}, .needs = .screen, .repeats = true },
    .{ .action = .prompt_next, .name = "client.prompt.next", .title = "Jump to Next Prompt", .category = "Pane", .keywords = "jump scroll next prompt command mark shell integration down forward", .chords = &.{"ctrl+shift+down"}, .needs = .screen, .repeats = true },
    .{ .action = .page_up, .name = "client.scroll.page_up", .title = "Scroll Page Up", .category = "Pane", .keywords = "scroll page up back scrollback history", .needs = .screen, .repeats = true },
    .{ .action = .page_down, .name = "client.scroll.page_down", .title = "Scroll Page Down", .category = "Pane", .keywords = "scroll page down forward scrollback history", .needs = .screen, .repeats = true },
    .{ .action = .find_open, .name = "client.find.open", .title = "Find…", .category = "Find", .keywords = "find search text scrollback highlight", .chords = &.{"ctrl+shift+f"}, .asks = true, .needs = .screen },
    .{ .action = .find_next, .name = "client.find.next", .title = "Find Next", .category = "Find", .keywords = "find search next forward match", .chords = &.{"ctrl+shift+g"}, .needs = .screen, .repeats = true },
    .{ .action = .find_previous, .name = "client.find.previous", .title = "Find Previous", .category = "Find", .keywords = "find search previous back match", .chords = &.{"ctrl+shift+alt+g"}, .needs = .finding, .repeats = true },
    .{ .action = .go_to_directory, .name = "pane.go_to_directory", .title = "Go to Directory…", .category = "Pane", .keywords = "go to directory folder cd open new tab browse", .chords = &.{"ctrl+shift+alt+g"}, .opens = true, .asks = true, .needs = .terminal_creator_unfinding },
    .{ .action = .send_key, .name = "pane.send_key", .title = "Send Key", .description = "Sends one key to the focused terminal, as if it had been pressed there.", .category = "Pane", .keywords = "send key terminal press chord binding", .needs = .pane, .repeats = true },
    .{ .action = .move_to_tab, .name = "pane.move_to_tab", .title = "Move Pane to Tab…", .category = "Pane", .keywords = "pane block move tab window send other existing join", .opens = true, .asks = true, .needs = .pane },
    .{ .action = .move_to_new_tab, .name = "pane.move_to_new_tab", .title = "Move Pane to New Tab", .category = "Pane", .keywords = "pane block move tab window send new own separate", .needs = .split },
    .{ .action = .go_to, .name = "pane.go_to", .title = "Go to Anything…", .category = "Pane", .keywords = "go to anything pane block tab session agent jump switch navigate find search tree overview", .chords = &.{"ctrl+shift+alt+p"}, .opens = true, .asks = true, .needs = .host },
    .{ .action = .view_activity, .name = "pane.view_activity", .title = "View Activity…", .category = "Pane", .keywords = "view activity active working blocked failed done agents programs status priority", .opens = true, .asks = true, .needs = .host },
    .{ .action = .host_switch, .name = "client.host.switch", .title = "Switch Host", .category = "Host", .keywords = "host remote machine server switch go", .opens = true, .asks = true },
    .{ .action = .host_add, .name = "client.host.add", .title = "Add Remote Host…", .category = "Host", .keywords = "host remote add server machine url http https connect", .asks = true },
    .{ .action = .host_remove, .name = "client.host.remove", .title = "Remove Host…", .category = "Host", .keywords = "remove forget delete disconnect host remote server machine", .opens = true, .asks = true },
    .{ .action = .host_disconnect, .name = "client.host.disconnect", .title = "Disconnect Host…", .category = "Host", .keywords = "disconnect pause stop offline turn off sleep host remote server machine", .opens = true },
    .{ .action = .host_connect, .name = "client.host.connect", .title = "Connect Host…", .category = "Host", .keywords = "connect resume start online turn on wake host remote server machine", .opens = true },
    .{ .action = .host_edit, .name = "client.host.edit", .title = "Edit Host…", .category = "Host", .keywords = "edit change rename url address icon host remote server machine", .opens = true, .asks = true },
    .{ .action = .microphone, .name = "client.host.microphone", .title = "Microphone…", .category = "Host", .keywords = "microphone audio sound voice talk record input host remote server machine turn on off", .opens = true, .asks = true },
    .{ .action = .speaker, .name = "client.host.speaker", .title = "Speaker…", .category = "Host", .keywords = "speaker audio sound hear listen play output host remote server machine turn on off", .opens = true, .asks = true },
    .{ .action = .forward_port, .name = "client.host.forward_port", .title = "Forward Port…", .category = "Host", .keywords = "port forward forwarding tunnel localhost open browser ssh -L local remote host", .asks = true, .needs = .host },
    .{ .action = .filter_focus, .name = "client.sidebar.filter.focus", .title = "Focus Tab Filter", .category = "View", .keywords = "filter search find type query focus keyboard sidebar activity tabs sessions hosts", .chords = &.{"ctrl+shift+alt+f"} },
    .{ .action = .activity_toggle, .name = "client.sidebar.activity.toggle", .title = "Toggle Activity", .category = "View", .keywords = "activity mode view filter working waiting attention programs status sidebar tabs", .chords = &.{"ctrl+shift+."} },
    .{ .action = .activity_by_priority, .name = "client.sidebar.activity.by_priority", .title = "Show Activity by Priority", .category = "View", .keywords = "activity mode view filter group grouping by priority blocked failed done working idle sidebar tabs" },
    .{ .action = .activity_by_session, .name = "client.sidebar.activity.by_session", .title = "Show Activity by Session", .category = "View", .keywords = "activity mode view filter group grouping by session sessions sidebar tabs" },
    .{ .action = .font_increase, .name = "client.font.increase", .title = "Increase Font Size", .category = "View", .keywords = "terminal font size larger bigger increase zoom text typography", .chords = &.{ "ctrl+shift+=", "ctrl+shift+alt+=" }, .repeats = true },
    .{ .action = .font_decrease, .name = "client.font.decrease", .title = "Decrease Font Size", .category = "View", .keywords = "terminal font size smaller decrease zoom text typography", .chords = &.{"ctrl+shift+-"}, .repeats = true },
    .{ .action = .font_reset, .name = "client.font.reset", .title = "Reset Font Size", .category = "View", .keywords = "terminal font size reset default original text typography", .chords = &.{"ctrl+shift+[Digit0]"} },
    .{ .action = .pane_stats_toggle, .name = "client.pane_stats.toggle", .title = "Toggle Pane Stats", .category = "View", .keywords = "stats statistics overlay frames fps redraw latency diagnostics debug frozen" },
    .{ .action = .pane_header_reveal, .name = "client.pane_header.reveal", .title = "Reveal Pane Header", .category = "View", .keywords = "show reveal peek pane header title hover hidden focused pane view", .needs = .screen },
    .{ .action = .pane_stats_check, .name = "client.pane_stats.check", .title = "Check Pane", .category = "Pane", .keywords = "check pane stats frozen stuck quiet stream diagnose debug", .needs = .pane },
    .{ .action = .notice_dismiss, .name = "client.notice.dismiss", .title = "Dismiss Notice", .category = "App", .keywords = "dismiss notice banner alert hide", .chords = &.{"ctrl+shift+alt+."} },
    .{ .action = .notice_details, .name = "client.notice.show_details", .title = "Show Notice Details", .category = "App", .keywords = "notice details show expand open banner alert error reason try again" },
    .{ .action = .config_reload, .name = "client.config.reload", .title = "Reload Config", .category = "View", .keywords = "config configuration reload reread apply init.lua lua keybindings shortcuts settings" },
    .{ .action = .config_copy_path, .name = "client.config.copy_path", .title = "Copy Config File Path", .category = "View", .keywords = "config configuration file path copy clipboard init.lua lua keybindings shortcuts settings location where" },
    .{ .action = .version_copy, .name = "client.version.copy", .title = "Copy Version Info", .description = "Copies the app and server versions to the clipboard.", .category = "App", .keywords = "version build number copy clipboard about app server release" },
    .{ .action = .debug_copy, .name = "client.debug.copy", .title = "Copy Debug Info", .description = "Copies a report of the app, system, server, and host state to the clipboard.", .category = "App", .keywords = "debug debugging info report copy clipboard diagnostics troubleshoot support bug commit build environment" },
    .{ .action = .diagnostics, .name = "client.diagnostics", .title = "Rex Diagnostics", .category = "App", .keywords = "diagnostics logs debug troubleshoot server report", .chords = &.{"ctrl+shift+alt+,"}, .asks = true },
    .{ .action = .shortcuts_edit, .name = "client.shortcuts.edit", .title = "Change Shortcut…", .category = "App", .keywords = "keyboard key binding bindings keybinding keybindings rebind record hotkey shortcut", .opens = true, .asks = true },
    .{ .action = .settings, .name = "client.settings", .title = "Settings…", .category = "App", .keywords = "preferences settings options configure", .chords = &.{"ctrl+shift+,"}, .asks = true },
    .{ .action = .agents_setup, .name = "client.agents.setup", .title = "Install Rex for Agents", .description = "Installs the Rex skill and hooks for Claude Code, Codex, and other agents.", .category = "App", .keywords = "rex skill install agent agents coding ai claude code codex cursor copilot gemini hook hooks setup", .asks = true },
    .{ .action = .theme_change, .name = "client.theme.change", .title = "Change Theme…", .category = "View", .keywords = "theme colour color scheme palette appearance", .opens = true, .asks = true },
    .{ .action = .theme_import, .name = "client.theme.import", .title = "Import Theme File", .description = "Imports a Ghostty theme or iTerm color file and selects it.", .category = "View", .keywords = "theme import ghostty iterm file colour color scheme palette", .asks = true },
    .{ .action = .appearance_switch, .name = "client.appearance.switch_mode", .title = "Switch Appearance Mode", .category = "View", .keywords = "appearance mode light dark toggle color scheme" },
    .{ .action = .mode_enter, .name = "client.mode.enter", .title = "Enter Mode", .description = "Makes the keys a mode binds perform, until the mode is left.", .category = "Keys", .keywords = "mode enter key table prefix resize modal", .hidden = true },
    .{ .action = .mode_exit, .name = "client.mode.exit", .title = "Exit Mode", .category = "Keys", .keywords = "mode exit leave quit key table escape", .needs = .mode },
    .{ .action = .mode_exit_all, .name = "client.mode.exit_all", .title = "Exit All Modes", .category = "Keys", .keywords = "mode exit leave quit all key table escape", .needs = .mode },
};

pub fn personal(action: Action) bool {
    return action == .shortcuts_edit or action == .agents_setup or flavorOf(action) != null;
}

pub fn under(layout: ToolbarLayout, action: Action) ?Action {
    if (layout == .left) return action;
    return switch (action) {
        .sidebar_toggle, .filter_focus, .activity_by_priority, .activity_by_session, .session_collapse, .session_expand, .session_collapse_others => null,
        .activity_toggle => .view_activity,
        else => action,
    };
}

pub fn flavorOf(action: Action) ?Flavor {
    return switch (action) {
        .microphone => .microphone,
        .speaker => .speaker,
        else => null,
    };
}

pub fn present(comptime T: type, buf: []T, items: []const ?T) []const T {
    var n: usize = 0;
    for (items) |item| if (item) |held| {
        buf[n] = held;
        n += 1;
    };
    return buf[0..n];
}

pub const Do = union(enum) { action: Action, session_up, session_down, into_current, to_session, reset, hosts_all, hosts_online, host_pick: u8, audio: Flavor };

pub const MenuItem = struct {
    do: Do,
    /// The menu's own words where they aren't the action's title: a
    /// toggle's other state ("Unmute Tab") or the row's ("Move Tab Up").
    label: ?[]const u8 = null,
    enabled: bool = true,
    /// Items of one section sit between separators.
    section: u2 = 0,
    /// A submenu: Move to Session ›.
    choices: []const Choice = &.{},
    /// A check item: whether it is ticked. Null is a plain item.
    ticked: ?bool = null,
    /// A theme icon drawn beside the words.
    icon: [:0]const u8,

    /// The item's words: its label, else its action's title, with an
    /// ellipsis on one that asks.
    pub fn text(self: MenuItem, buf: []u8) []const u8 {
        if (self.label) |held| return held;
        const s = switch (self.do) {
            .action => |a| spec(a),
            else => return "",
        };
        const ellipsis = s.asks and !std.mem.endsWith(u8, s.title, "…");
        return std.fmt.bufPrint(buf, "{s}{s}", .{ s.title, if (ellipsis) "…" else "" }) catch s.title;
    }
};

pub const Choice = struct { label: []const u8, session: api.SessionId };

/// Room for the footer's menu: All Hosts, Online Hosts and each host.
pub const max_menu = 16;

/// A tab row's menu, or an Activity row's (`activity`): muted and marked
/// turn the toggles' words; first and last disable the moves in the
/// session's order; `others`: the host's other sessions, for Move to
/// Session ›.
pub const TabCtx = struct { muted: bool = false, marked: bool = false, activity: bool = false, first: bool = false, last: bool = false, joins_shown_tab: bool = false, others: []const Choice = &.{}, layout: ToolbarLayout = .left };

/// Rex.app's items in its order: an
/// Activity row's leaves out Move to Session and can't move in the order.
pub fn tabMenu(buf: *[max_menu]MenuItem, ctx: TabCtx) []const MenuItem {
    const above = ctx.layout == .above;
    return present(MenuItem, buf, &.{
        .{ .do = .{ .action = .tab_rename }, .icon = "document-edit-symbolic" },
        .{ .do = .{ .action = .tab_mute }, .label = if (ctx.muted) "Unmute Tab" else null, .icon = if (ctx.muted) "audio-volume-high-symbolic" else "audio-volume-muted-symbolic" },
        .{ .do = .{ .action = .tab_unread }, .label = if (ctx.marked) "Mark as Read" else null, .icon = if (ctx.marked) "nom-read-symbolic" else "nom-unread-symbolic" },
        .{ .do = .{ .action = .tab_move_backward }, .label = if (above) "Move Tab Left" else "Move Tab Up", .icon = if (above) "go-previous-symbolic" else "go-up-symbolic", .enabled = !ctx.activity and !ctx.first, .section = 1 },
        .{ .do = .{ .action = .tab_move_forward }, .label = if (above) "Move Tab Right" else "Move Tab Down", .icon = if (above) "go-next-symbolic" else "go-down-symbolic", .enabled = !ctx.activity and !ctx.last, .section = 1 },
        if (ctx.joins_shown_tab) .{ .do = .into_current, .label = "Move into Current Tab", .icon = "nom-split-right-symbolic", .section = 1 } else null,
        if (ctx.activity or ctx.others.len == 0) null else .{ .do = .to_session, .label = "Move to Session", .icon = "nom-move-to-symbolic", .section = 1, .choices = ctx.others },
        .{ .do = .{ .action = .tab_close }, .icon = "window-close-symbolic", .section = 2 },
    });
}

pub const MenuAudio = struct { microphone: ?bool = null, speaker: ?bool = null };

/// A session heading's menu.
pub fn sessionMenu(buf: *[max_menu]MenuItem, first: bool, last: bool, audio: MenuAudio) []const MenuItem {
    return present(MenuItem, buf, &.{
        .{ .do = .{ .action = .tab_new }, .label = "New Tab in Session", .icon = "list-add-symbolic" },
        .{ .do = .{ .action = .session_rename }, .icon = "document-edit-symbolic" },
        .{ .do = .session_up, .label = "Move Session Up", .icon = "go-up-symbolic", .enabled = !first, .section = 1 },
        .{ .do = .session_down, .label = "Move Session Down", .icon = "go-down-symbolic", .enabled = !last, .section = 1 },
        if (audio.microphone) |on| .{ .do = .{ .action = .microphone }, .icon = "audio-input-microphone-symbolic", .ticked = on, .section = 2 } else null,
        if (audio.speaker) |on| .{ .do = .{ .action = .speaker }, .icon = "audio-speakers-symbolic", .ticked = on, .section = 2 } else null,
        .{ .do = .{ .action = .session_close }, .icon = "window-close-symbolic", .section = 3 },
    });
}

/// What a pane's header and its menu read of the pane.
pub const PaneCtx = struct { floating: bool = false, zoomed: bool = false, lone: bool = false };

/// A pane header's menu, Rex.app's: Float Pane reads Dock
/// Pane on a float.
pub fn paneMenu(buf: *[max_menu]MenuItem, ctx: PaneCtx) []const MenuItem {
    return present(MenuItem, buf, &.{
        .{ .do = .{ .action = .rename }, .icon = "document-edit-symbolic" },
        .{ .do = .reset, .label = "Reset Terminal", .icon = "view-refresh-symbolic" },
        .{ .do = .{ .action = .split_right }, .label = "Split Right", .icon = "nom-split-right-symbolic", .section = 1 },
        .{ .do = .{ .action = .split_down }, .label = "Split Down", .icon = "nom-split-down-symbolic", .section = 1 },
        .{ .do = .{ .action = .float }, .label = if (ctx.floating) "Dock Pane" else null, .icon = "nom-float-symbolic", .section = 2 },
        .{ .do = .{ .action = .zoom }, .icon = "nom-zoom-symbolic", .section = 2 },
        .{ .do = .{ .action = .close }, .icon = "window-close-symbolic", .section = 3 },
    });
}

/// A pane header's button: its action, the words its tooltip gives before
/// the chord, its icon, and whether it is lit.
pub const Button = struct { action: Action, label: []const u8, icon: [:0]const u8, lit: bool = false, enabled: bool = true };

pub const max_buttons = 6;

/// Rex.app's header buttons, at the header's right:
/// on a float, Float Pane is lit and reads Dock Pane, and a "–" comes
/// before Close. Zoom Pane is lit while the pane is zoomed.
pub fn paneButtons(buf: *[max_buttons]Button, ctx: PaneCtx) []const Button {
    return present(Button, buf, &.{
        .{ .action = .split_right, .label = "Split Right", .icon = "nom-split-right-symbolic" },
        .{ .action = .split_down, .label = "Split Down", .icon = "nom-split-down-symbolic" },
        .{ .action = .float, .label = if (ctx.floating) "Dock Pane" else "Float Pane", .icon = "nom-float-symbolic", .lit = ctx.floating, .enabled = !ctx.lone },
        .{ .action = .zoom, .label = "Zoom Pane", .icon = "nom-zoom-symbolic", .lit = ctx.zoomed, .enabled = !ctx.lone or ctx.zoomed },
        if (ctx.floating) .{ .action = .minimize_floating, .label = "Minimize Floating Window", .icon = "window-minimize-symbolic" } else null,
        .{ .action = .close, .label = "Close Pane", .icon = "window-close-symbolic", .enabled = !ctx.lone },
    });
}

/// Where Move Up or Down puts item `i` of `n` in rex's order: before the
/// item at an index, at the end, or nowhere when it is first or last.
pub const Move = union(enum) { stays, before: usize, last };

pub fn moveTo(n: usize, i: usize, up: bool) Move {
    if (up) return if (i == 0) .stays else .{ .before = i - 1 };
    if (i + 1 >= n) return .stays;
    return if (i + 2 < n) .{ .before = i + 2 } else .last;
}

pub const Closes = enum { pane, tab, window };

pub fn closes(pane: bool, tab: bool) Closes {
    return if (pane) .pane else if (tab) .tab else .window;
}

pub fn readsView(action: Action) bool {
    return switch (spec(action).needs) {
        .session, .pane, .terminal_creator, .terminal_creator_unfinding, .screen, .floating, .finding, .split => true,
        .always, .any_host, .host, .mode => switch (action) {
            .close_any, .tab_goto, .session_next, .session_previous, .navigate_back, .navigate_forward, .forward_port => true,
            .copy_mode_move, .copy_mode_select, .copy_mode_swap_ends, .copy_mode_yank, .copy_mode_copy_to_line_end, .copy_mode_search, .copy_mode_search_again, .copy_mode_find, .copy_mode_find_again, .copy_mode_count => true,
            else => false,
        },
    };
}

pub fn unsettles(method: []const u8, named: bool, next: ?Action) bool {
    const Call = enum { @"block.event", @"client.key", @"session.focus_window", @"session.own_block", @"session.zoom_block", @"session.swap_blocks", @"session.move_window", @"session.float_block", @"session.move_block", @"session.focus_direction", @"session.focus_next_pane", @"session.focus_previous_pane", @"session.new_window", @"session.new_split", @"session.new_layer" };
    return switch (std.meta.stringToEnum(Call, method) orelse return true) {
        .@"block.event", .@"client.key", .@"session.focus_window", .@"session.own_block" => false,
        .@"session.zoom_block" => named,
        .@"session.swap_blocks", .@"session.move_window", .@"session.float_block", .@"session.move_block" => switch (next orelse return true) {
            .send_key, .zoom, .close, .tab_new, .split_left, .split_right, .split_up, .split_down => false,
            else => |a| !movesFocus(a),
        },
        .@"session.focus_direction", .@"session.focus_next_pane", .@"session.focus_previous_pane" => switch (next orelse return true) {
            .tab_goto, .tab_next, .tab_previous => false,
            else => |a| !movesFocus(a),
        },
        .@"session.new_window", .@"session.new_split", .@"session.new_layer" => next != .tab_new,
    };
}

fn movesFocus(action: Action) bool {
    return std.mem.startsWith(u8, spec(action).name, "pane.focus");
}

pub fn byName(name: []const u8) ?*const Spec {
    for (&table) |*s| if (std.mem.eql(u8, s.name, name)) return s;
    return null;
}

pub fn spec(action: Action) *const Spec {
    for (&table) |*s| if (s.action == action) return s;
    unreachable;
}

pub fn gotoIndex(chord: []const u8) ?u32 {
    const at = std.mem.indexOf(u8, chord, "[Digit") orelse return null;
    if (at + 7 >= chord.len) return null;
    return std.fmt.parseInt(u32, chord[at + 6 .. at + 7], 10) catch null;
}

const testing = std.testing;

test "every action has one row with rex's name, Go to Tab chords name their index, each need holds only where it should, the row and pane header menus and the header's buttons hold Rex.app's items, and a move in rex's order lands where it should" {
    for (std.enums.values(Action)) |action| {
        var rows: usize = 0;
        for (table) |s| if (s.action == action) {
            rows += 1;
        };
        try std.testing.expectEqual(@as(usize, 1), rows);
    }
    try std.testing.expectEqual(Action.tab_new, byName("client.tab.new").?.action);
    try std.testing.expectEqualStrings("ctrl+shift+t", spec(.tab_new).chords[0]);
    const none: Ctx = .{};
    const host: Ctx = .{ .host_up = true };
    const session: Ctx = .{ .host_up = true, .session = true };
    const pane: Ctx = .{ .host_up = true, .session = true, .focused_creator = "com.superlogical.terminal", .screen = true };
    const floating: Ctx = .{ .host_up = true, .session = true, .focused_creator = "com.superlogical.terminal", .floating = true };
    const other: Ctx = .{ .host_up = true, .session = true, .focused_creator = "example.demo", .screen = true };
    const Case = struct { action: Action, ctx: Ctx, available: bool };
    const cases = [_]Case{
        .{ .action = .palette_toggle, .ctx = none, .available = true },
        .{ .action = .shortcuts_edit, .ctx = none, .available = true },
        .{ .action = .session_new, .ctx = none, .available = false },
        .{ .action = .session_new, .ctx = host, .available = true },
        .{ .action = .tab_new, .ctx = host, .available = false },
        .{ .action = .tab_new, .ctx = session, .available = true },
        .{ .action = .close, .ctx = session, .available = false },
        .{ .action = .close, .ctx = pane, .available = true },
        .{ .action = .send_key, .ctx = session, .available = false },
        .{ .action = .minimize_floating, .ctx = pane, .available = false },
        .{ .action = .minimize_floating, .ctx = floating, .available = true },
        .{ .action = .minimize_all_floating, .ctx = pane, .available = false },
        .{ .action = .minimize_all_floating, .ctx = floating, .available = true },
        .{ .action = .tab_goto, .ctx = .{ .other_host_up = true }, .available = true },
        .{ .action = .session_switch, .ctx = .{ .other_host_up = true }, .available = true },
        .{ .action = .undo_close, .ctx = .{ .other_host_up = true }, .available = true },
        .{ .action = .session_new, .ctx = .{ .other_host_up = true }, .available = false },
        .{ .action = .mode_enter, .ctx = none, .available = true },
        .{ .action = .mode_exit, .ctx = floating, .available = false },
        .{ .action = .mode_exit, .ctx = .{ .modes = 1 }, .available = true },
        .{ .action = .mode_exit_all, .ctx = .{ .modes = 2 }, .available = true },
        .{ .action = .window_close, .ctx = none, .available = true },
        .{ .action = .close_others, .ctx = session, .available = false },
        .{ .action = .close_others, .ctx = pane, .available = true },
        .{ .action = .tab_close_others, .ctx = host, .available = false },
        .{ .action = .tab_close_others, .ctx = session, .available = true },
        .{ .action = .session_refresh, .ctx = none, .available = false },
        .{ .action = .session_select, .ctx = host, .available = true },
        .{ .action = .balance, .ctx = host, .available = false },
        .{ .action = .balance, .ctx = session, .available = true },
        .{ .action = .resize, .ctx = session, .available = false },
        .{ .action = .resize, .ctx = pane, .available = true },
        .{ .action = .insert_file, .ctx = session, .available = false },
        .{ .action = .insert_photo, .ctx = pane, .available = true },
        .{ .action = .copy_id, .ctx = pane, .available = true },
        .{ .action = .find_previous, .ctx = .{ .screen = true, .finding = true }, .available = true },
        .{ .action = .copy, .ctx = .{ .screen = true }, .available = true },
        .{ .action = .paste, .ctx = .{ .screen = true }, .available = false },
        .{ .action = .go_to_directory, .ctx = session, .available = false },
        .{ .action = .go_to_directory, .ctx = .{ .host_up = true, .session = true, .focused_creator = "com.superlogical.terminal", .screen = true, .finding = true }, .available = false },
        .{ .action = .insert_path, .ctx = other, .available = false },
        .{ .action = .insert_file, .ctx = other, .available = false },
        .{ .action = .insert_photo, .ctx = other, .available = false },
        .{ .action = .go_to_directory, .ctx = other, .available = false },
    };
    for (cases) |case| try std.testing.expectEqual(case.available, spec(case.action).needs.holds(case.ctx));
    // Run takes Copy and Find Previous with the host down, and refuses Paste then.
    try testing.expect(spec(.copy).needs.onScreen());
    try testing.expect(spec(.find_previous).needs.onScreen());
    try testing.expect(!spec(.paste).needs.onScreen());
    try std.testing.expect(!spec(.move_to_new_tab).needs.listed(pane) and spec(.move_to_new_tab).needs.listed(.{ .host_up = true, .session = true, .focused_creator = "x", .panes = 2 }));
    for (table) |s| if (s.needs != .split) try std.testing.expect(s.needs.listed(.{}));
    try std.testing.expect(!spec(.insert_path).needs.fits(other));
    try std.testing.expect(spec(.go_to_directory).needs.fits(.{ .focused_creator = "com.superlogical.terminal", .finding = true }));
    try std.testing.expectEqual(Action.pane_stats_toggle, byName("client.pane_stats.toggle").?.action);
    try std.testing.expectEqual(@as(usize, 0), spec(.pane_stats_toggle).chords.len + spec(.pane_stats_check).chords.len);
    try testing.expectEqual(Action.quick_look, byName("client.quick_look").?.action);
    try testing.expectEqualStrings("Preview File", spec(.quick_look).title);
    try testing.expectEqualStrings("Shows the file under the pointer.", spec(.quick_look).description);
    try testing.expectEqual(Need.pane, spec(.quick_look).needs);
    try std.testing.expectEqual(Action.notice_dismiss, byName("client.notice.dismiss").?.action);
    try std.testing.expectEqualStrings("ctrl+shift+alt+.", spec(.notice_dismiss).chords[0]);
    try testing.expectEqual(@as(usize, 0), spec(.notice_details).chords.len);
    try std.testing.expectEqualStrings("ctrl+shift+.", byName("client.sidebar.activity.toggle").?.chords[0]);
    try std.testing.expectEqualStrings("Show Activity by Session", byName("client.sidebar.activity.by_session").?.title);
    try std.testing.expectEqualStrings("Show Activity by Priority", byName("client.sidebar.activity.by_priority").?.title);
    try std.testing.expectEqual(Action.config_reload, byName("client.config.reload").?.action);
    try std.testing.expectEqualStrings("Reload Config", spec(.config_reload).title);
    try std.testing.expectEqual(Action.config_copy_path, byName("client.config.copy_path").?.action);
    try std.testing.expectEqualStrings("Copy Version Info", spec(.version_copy).title);
    try std.testing.expectEqual(Action.debug_copy, byName("client.debug.copy").?.action);
    try testing.expectEqual(@as(usize, 0), spec(.version_copy).chords.len + spec(.debug_copy).chords.len);
    try std.testing.expectEqualStrings("Settings…", spec(.settings).title);
    try std.testing.expectEqualStrings("Install Rex for Agents", byName("client.agents.setup").?.title);
    try testing.expect(byName("client.shortcuts.edit").?.opens and byName("client.shortcuts.edit").?.asks and spec(.shortcuts_edit).chords.len == 0);
    try std.testing.expectEqualStrings("ctrl+shift+,", spec(.settings).chords[0]);
    try testing.expectEqualStrings("ctrl+shift+alt+,", byName("client.diagnostics").?.chords[0]);
    try testing.expectEqualStrings("Rex Diagnostics", spec(.diagnostics).title);
    try std.testing.expectEqualStrings("Change Theme…", byName("client.theme.change").?.title);
    try std.testing.expectEqualStrings("Import Theme File", byName("client.theme.import").?.title);
    try std.testing.expectEqual(Action.appearance_switch, byName("client.appearance.switch_mode").?.action);
    try std.testing.expectEqual(@as(usize, 0), spec(.theme_change).chords.len + spec(.theme_import).chords.len + spec(.appearance_switch).chords.len);
    try std.testing.expectEqualStrings("Copy Config File Path", spec(.config_copy_path).title);
    try testing.expectEqual(@as(usize, 0), spec(.config_reload).chords.len + spec(.config_copy_path).chords.len);
    try testing.expectEqual(Action.session_new_on_host, byName("session.new.on_host").?.action);
    try testing.expectEqualStrings("ctrl+shift+alt+n", spec(.session_new_on_host).chords[0]);
    // Reveal Toolbar has no chord on Linux.
    try testing.expectEqualStrings("Reveal Toolbar", spec(.toolbar_reveal).title);
    try testing.expect(spec(.toolbar_reveal).chords.len == 0 and spec(.toolbar_reveal).needs == .always);
    try testing.expectEqualStrings("", spec(.toolbar_reveal).description);
    try testing.expectEqualStrings("Toggle Toolbar Layout", byName("client.tab_style.toggle").?.title);
    try testing.expectEqualStrings("ctrl+shift+alt+s", spec(.toolbar_layout_toggle).chords[0]);
    for ([_][]const u8{ "Toggle Sidebar", "Focus Tab Filter", "Show Activity by Priority", "Show Activity by Session", "Collapse Session", "Expand Session", "Collapse Other Sessions" }) |title| {
        const only = for (table) |s| {
            if (std.mem.eql(u8, s.title, title)) break s.action;
        } else return error.NoSuchCommand;
        try testing.expectEqual(@as(?Action, null), under(.above, only));
        try testing.expectEqual(@as(?Action, only), under(.left, only));
    }
    try testing.expectEqual(@as(?Action, .view_activity), under(.above, .activity_toggle));
    try testing.expectEqual(@as(?Action, .activity_toggle), under(.left, .activity_toggle));
    try testing.expectEqual(@as(?Action, .toolbar_reveal), under(.above, .toolbar_reveal));
    try testing.expectEqual(Action.tab_unread, byName("client.tab.unread").?.action);
    try testing.expectEqualStrings("ctrl+shift+alt+u", spec(.tab_unread).chords[0]);
    try testing.expectEqualStrings("Mute Tab", byName("client.tab.mute").?.title);
    for ([_]Action{ .tab_new, .tab_goto, .close, .close_any, .find_open, .navigate_back, .session_close, .session_rename, .session_next, .copy_mode_yank }) |reads| try testing.expect(readsView(reads));
    for ([_]Action{ .palette_toggle, .session_new, .session_select, .undo_close, .go_to, .mode_exit }) |free| try testing.expect(!readsView(free));
    for ([_]struct { sent: []const u8, named: bool = false, next: ?Action = .send_key, unsettles: bool }{
        .{ .sent = "session.focus_window", .next = null, .unsettles = false },
        .{ .sent = "client.key", .next = null, .unsettles = false },
        .{ .sent = "session.swap_blocks", .next = null, .unsettles = true },
        .{ .sent = "session.zoom_block", .unsettles = false },
        .{ .sent = "session.zoom_block", .named = true, .unsettles = true },
        .{ .sent = "session.swap_blocks", .unsettles = false },
        .{ .sent = "session.swap_blocks", .next = .move_right, .unsettles = true },
        .{ .sent = "session.move_window", .next = .split_down, .unsettles = false },
        .{ .sent = "session.move_window", .next = .tab_move_forward, .unsettles = true },
        .{ .sent = "session.focus_direction", .unsettles = true },
        .{ .sent = "session.focus_direction", .next = .focus_next, .unsettles = false },
        .{ .sent = "session.focus_direction", .next = .tab_next, .unsettles = false },
        .{ .sent = "session.new_window", .unsettles = true },
        .{ .sent = "session.new_window", .next = .tab_new, .unsettles = false },
        .{ .sent = "block.close", .unsettles = true },
        .{ .sent = "session.nobody_classed", .unsettles = true },
    }) |row| {
        errdefer std.debug.print("{s} then {?t}\n", .{ row.sent, row.next });
        try testing.expectEqual(row.unsettles, unsettles(row.sent, row.named, row.next));
    }
    inline for (.{ "session.collapse", "session.expand", "session.collapse_others" }) |name| try testing.expect(byName(name).?.needs == .session);
    for (table) |s| try testing.expect(s.hidden == (s.action == .mode_enter or s.action == .resize or std.mem.startsWith(u8, s.name, "pane.copy_mode.") and s.action != .copy_mode_enter and s.action != .copy_mode_exit));
    try testing.expect(spec(.move_to_tab).opens and spec(.session_switch).opens and !spec(.tab_rename).opens);
    for ([_]Action{ .microphone, .speaker }) |sound| {
        try testing.expect(spec(sound).opens);
    }
    try testing.expect(spec(.go_to).opens and spec(.view_activity).opens and spec(.view_activity).chords.len == 0);
    for ([_]struct { action: Action, name: []const u8, title: []const u8 }{
        .{ .action = .host_switch, .name = "client.host.switch", .title = "Switch Host" },
        .{ .action = .host_add, .name = "client.host.add", .title = "Add Remote Host…" },
        .{ .action = .host_remove, .name = "client.host.remove", .title = "Remove Host…" },
        .{ .action = .host_disconnect, .name = "client.host.disconnect", .title = "Disconnect Host…" },
        .{ .action = .host_connect, .name = "client.host.connect", .title = "Connect Host…" },
        .{ .action = .host_edit, .name = "client.host.edit", .title = "Edit Host…" },
        .{ .action = .microphone, .name = "client.host.microphone", .title = "Microphone…" },
        .{ .action = .speaker, .name = "client.host.speaker", .title = "Speaker…" },
    }) |h| {
        try testing.expectEqual(h.action, byName(h.name).?.action);
        try testing.expectEqualStrings(h.title, spec(h.action).title);
        try testing.expect(spec(h.action).chords.len == 0 and spec(h.action).needs.holds(none));
    }
    // The terminal's: Select All and the pages have no chord; the prompt
    // jumps take cmd+up and cmd+down's Ctrl+Shift.
    try std.testing.expectEqual(Action.select_all, byName("pane.select_all").?.action);
    try std.testing.expectEqual(Action.page_up, byName("client.scroll.page_up").?.action);
    try std.testing.expectEqual(Action.page_down, byName("client.scroll.page_down").?.action);
    try std.testing.expectEqual(@as(usize, 0), spec(.select_all).chords.len + spec(.page_up).chords.len + spec(.page_down).chords.len);
    try std.testing.expectEqualStrings("ctrl+shift+up", byName("client.prompt.previous").?.chords[0]);
    try std.testing.expectEqualStrings("ctrl+shift+down", byName("client.prompt.next").?.chords[0]);
    // Enter Copy Mode's shift+cmd+c reads as Ctrl+Shift+Alt+C, and Insert
    // Path's ctrl+cmd+i as cmd's Ctrl+Shift.
    try std.testing.expectEqualStrings("ctrl+shift+alt+c", byName("pane.copy_mode.enter").?.chords[0]);
    try std.testing.expectEqualStrings("ctrl+shift+i", byName("pane.insert_path").?.chords[0]);
    for ([_][]const u8{ "exit", "move", "select", "swap_ends", "yank", "copy_to_line_end", "search", "search_again", "find", "find_again", "count" }) |name| {
        var buf: [48]u8 = undefined;
        try std.testing.expectEqual(@as(usize, 0), byName(try std.fmt.bufPrint(&buf, "pane.copy_mode.{s}", .{name})).?.chords.len);
    }
    // Find's cmd+f, cmd+g and shift+cmd+g, by the same rule.
    try std.testing.expectEqualStrings("ctrl+shift+f", byName("client.find.open").?.chords[0]);
    try std.testing.expectEqualStrings("ctrl+shift+g", byName("client.find.next").?.chords[0]);

    const Want = struct { text: []const u8, icon: []const u8, enabled: bool = true, section: u2 = 0, choices: usize = 0, ticked: ?bool = null };
    const Menus = struct {
        fn expect(want: []const Want, got: []const MenuItem) !void {
            var buf: [96]u8 = undefined;
            for (want, 0..) |w, i| {
                if (i >= got.len) {
                    std.debug.print("item {d} (\"{s}\") is missing\n", .{ i, w.text });
                    return error.TestExpectedEqual;
                }
                const g = got[i];
                for ([_][2][]const u8{ .{ w.text, g.text(&buf) }, .{ w.icon, g.icon } }) |pair| testing.expectEqualStrings(pair[0], pair[1]) catch |err| {
                    std.debug.print("item {d}\n", .{i});
                    return err;
                };
                if (w.enabled != g.enabled or w.section != g.section or w.choices != g.choices.len or !std.meta.eql(w.ticked, g.ticked)) {
                    std.debug.print("item {d} (\"{s}\"): enabled {any} section {d} choices {d} ticked {?}\n", .{ i, w.text, g.enabled, g.section, g.choices.len, g.ticked });
                    return error.TestExpectedEqual;
                }
            }
            try testing.expectEqual(want.len, got.len);
        }
    };
    var menu: [max_menu]MenuItem = undefined;
    const two = [_]Choice{ .{ .label = "logs", .session = api.testId(api.SessionId, 2) }, .{ .label = "play", .session = api.testId(api.SessionId, 3) } };
    try Menus.expect(&.{
        .{ .text = "Rename Tab…", .icon = "document-edit-symbolic" },
        .{ .text = "Mute Tab", .icon = "audio-volume-muted-symbolic" },
        .{ .text = "Mark as Unread", .icon = "nom-unread-symbolic" },
        .{ .text = "Move Tab Up", .icon = "go-up-symbolic", .section = 1 },
        .{ .text = "Move Tab Down", .icon = "go-down-symbolic", .section = 1 },
        .{ .text = "Move into Current Tab", .icon = "nom-split-right-symbolic", .section = 1 },
        .{ .text = "Move to Session", .icon = "nom-move-to-symbolic", .section = 1, .choices = 2 },
        .{ .text = "Close Tab", .icon = "window-close-symbolic", .section = 2 },
    }, tabMenu(&menu, .{ .joins_shown_tab = true, .others = &two }));
    try Menus.expect(&.{
        .{ .text = "Rename Tab…", .icon = "document-edit-symbolic" },
        .{ .text = "Unmute Tab", .icon = "audio-volume-high-symbolic" },
        .{ .text = "Mark as Read", .icon = "nom-read-symbolic" },
        .{ .text = "Move Tab Up", .icon = "go-up-symbolic", .enabled = false, .section = 1 },
        .{ .text = "Move Tab Down", .icon = "go-down-symbolic", .section = 1 },
        .{ .text = "Close Tab", .icon = "window-close-symbolic", .section = 2 },
    }, tabMenu(&menu, .{ .muted = true, .marked = true, .first = true }));
    try Menus.expect(&.{
        .{ .text = "Rename Tab…", .icon = "document-edit-symbolic" },
        .{ .text = "Mute Tab", .icon = "audio-volume-muted-symbolic" },
        .{ .text = "Mark as Unread", .icon = "nom-unread-symbolic" },
        .{ .text = "Move Tab Left", .icon = "go-previous-symbolic", .section = 1 },
        .{ .text = "Move Tab Right", .icon = "go-next-symbolic", .enabled = false, .section = 1 },
        .{ .text = "Close Tab", .icon = "window-close-symbolic", .section = 2 },
    }, tabMenu(&menu, .{ .last = true, .layout = .above }));
    const last = tabMenu(&menu, .{ .last = true, .others = two[0..1] });
    try testing.expect(last[3].enabled and !last[4].enabled and last[5].choices.len == 1);
    try Menus.expect(&.{
        .{ .text = "Rename Tab…", .icon = "document-edit-symbolic" },
        .{ .text = "Mute Tab", .icon = "audio-volume-muted-symbolic" },
        .{ .text = "Mark as Unread", .icon = "nom-unread-symbolic" },
        .{ .text = "Move Tab Up", .icon = "go-up-symbolic", .enabled = false, .section = 1 },
        .{ .text = "Move Tab Down", .icon = "go-down-symbolic", .enabled = false, .section = 1 },
        .{ .text = "Move into Current Tab", .icon = "nom-split-right-symbolic", .section = 1 },
        .{ .text = "Close Tab", .icon = "window-close-symbolic", .section = 2 },
    }, tabMenu(&menu, .{ .activity = true, .joins_shown_tab = true, .others = &two }));
    try Menus.expect(&.{
        .{ .text = "New Tab in Session", .icon = "list-add-symbolic" },
        .{ .text = "Rename Session…", .icon = "document-edit-symbolic" },
        .{ .text = "Move Session Up", .icon = "go-up-symbolic", .section = 1 },
        .{ .text = "Move Session Down", .icon = "go-down-symbolic", .enabled = false, .section = 1 },
        .{ .text = "Close Session", .icon = "window-close-symbolic", .section = 3 },
    }, sessionMenu(&menu, false, true, .{}));
    try Menus.expect(&.{
        .{ .text = "New Tab in Session", .icon = "list-add-symbolic" },
        .{ .text = "Rename Session…", .icon = "document-edit-symbolic" },
        .{ .text = "Move Session Up", .icon = "go-up-symbolic", .enabled = false, .section = 1 },
        .{ .text = "Move Session Down", .icon = "go-down-symbolic", .enabled = false, .section = 1 },
        .{ .text = "Microphone…", .icon = "audio-input-microphone-symbolic", .section = 2, .ticked = true },
        .{ .text = "Speaker…", .icon = "audio-speakers-symbolic", .section = 2, .ticked = false },
        .{ .text = "Close Session", .icon = "window-close-symbolic", .section = 3 },
    }, sessionMenu(&menu, true, true, .{ .microphone = true, .speaker = false }));
    const pane_items = [_]Want{
        .{ .text = "Rename Pane…", .icon = "document-edit-symbolic" },
        .{ .text = "Reset Terminal", .icon = "view-refresh-symbolic" },
        .{ .text = "Split Right", .icon = "nom-split-right-symbolic", .section = 1 },
        .{ .text = "Split Down", .icon = "nom-split-down-symbolic", .section = 1 },
        .{ .text = "Float Pane", .icon = "nom-float-symbolic", .section = 2 },
        .{ .text = "Zoom Pane", .icon = "nom-zoom-symbolic", .section = 2 },
        .{ .text = "Close Pane", .icon = "window-close-symbolic", .section = 3 },
    };
    try Menus.expect(&pane_items, paneMenu(&menu, .{}));
    var docked = pane_items;
    docked[4].text = "Dock Pane";
    try Menus.expect(&docked, paneMenu(&menu, .{ .floating = true }));
    var bb: [max_buttons]Button = undefined;
    const tiled = paneButtons(&bb, .{});
    try testing.expect(tiled.len == 5 and tiled[0].action == .split_right and tiled[2].action == .float and !tiled[2].lit and !tiled[3].lit and tiled[4].action == .close);
    const floated = paneButtons(&bb, .{ .floating = true });
    try testing.expect(floated.len == 6 and floated[2].lit and floated[4].action == .minimize_floating and floated[5].action == .close);
    try testing.expectEqualStrings("Dock Pane", floated[2].label);
    try testing.expect(paneButtons(&bb, .{ .zoomed = true })[3].lit);
    for (paneButtons(&bb, .{})) |held| try testing.expect(held.enabled);
    for (paneButtons(&bb, .{ .floating = true })) |held| try testing.expect(held.enabled);
    for (paneButtons(&bb, .{ .lone = true }), [_]bool{ true, true, false, false, false }) |held, want| try testing.expectEqual(want, held.enabled);
    for (paneButtons(&bb, .{ .lone = true, .zoomed = true }), [_]bool{ true, true, false, true, false }) |held, want| try testing.expectEqual(want, held.enabled);

    const MoveCase = struct { n: usize, i: usize, up: bool, want: Move };
    for ([_]MoveCase{
        .{ .n = 3, .i = 0, .up = true, .want = .stays },
        .{ .n = 3, .i = 1, .up = true, .want = .{ .before = 0 } },
        .{ .n = 3, .i = 2, .up = true, .want = .{ .before = 1 } },
        .{ .n = 3, .i = 0, .up = false, .want = .{ .before = 2 } },
        .{ .n = 3, .i = 1, .up = false, .want = .last },
        .{ .n = 3, .i = 2, .up = false, .want = .stays },
    }, 0..) |case, i| testing.expectEqual(case.want, moveTo(case.n, case.i, case.up)) catch |err| {
        std.debug.print("move case {d}\n", .{i});
        return err;
    };
    try std.testing.expectEqual(Closes.pane, closes(true, true));
    try std.testing.expectEqual(Closes.pane, closes(true, false));
    try std.testing.expectEqual(Closes.tab, closes(false, true));
    try std.testing.expectEqual(Closes.window, closes(false, false));
    try std.testing.expectEqualStrings("ctrl+shift+r", spec(.session_refresh).chords[0]);
}
