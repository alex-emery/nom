//! The Settings window's model: every row's page, group, title, config key and search words, the search over them, and the settings as the palette lists them: each one's name, the values or text it asks for, and config.toml's text once one is set.
const std = @import("std");
const config = @import("config.zig");
const palette = @import("palette.zig");
const lists = @import("rows.zig");
const fixture = @import("fixture.zig");

/// Rex.app's pages, in its order. A page with no rows has no
/// sidebar row; connection's Server and Remote Hosts and keys' Shortcuts plug
/// in as pages their domains draw (Row.custom).
pub const Page = enum { general, server, remote_hosts, interface, themes, terminal, shortcuts, integrations, notifications, diagnostics };

pub fn pageTitle(p: Page) []const u8 {
    return switch (p) {
        .general => "General",
        .server => "Server",
        .remote_hosts => "Remote Hosts",
        .interface => "Interface",
        .themes => "Themes",
        .terminal => "Terminal",
        .shortcuts => "Shortcuts",
        .integrations => "Integrations",
        .notifications => "Notifications",
        .diagnostics => "Diagnostics",
    };
}

/// A symbolic icon of the desktop's theme for each page.
pub fn pageIcon(p: Page) [:0]const u8 {
    return switch (p) {
        .general => "preferences-system-symbolic",
        .server => "network-server-symbolic",
        .remote_hosts => "network-workgroup-symbolic",
        .interface => "preferences-desktop-appearance-symbolic",
        .themes => "applications-graphics-symbolic",
        .terminal => "utilities-terminal-symbolic",
        .shortcuts => "preferences-desktop-keyboard-shortcuts-symbolic",
        .integrations => "application-x-addon-symbolic",
        .notifications => "preferences-system-notifications-symbolic",
        .diagnostics => "power-profile-performance-symbolic",
    };
}

/// A row a domain draws itself, found by search like any other.
pub const Custom = enum { none, app_version, import_theme, remote_hosts, server, shortcuts, integrations, fallback_fonts, trusted_links, diagnostics };

pub const Row = struct {
    page: Page,
    group: []const u8,
    title: []const u8,
    name: []const u8 = "",
    subtitle: []const u8 = "",
    /// The setting's field path in config.Config, "font.size", or empty for a row a domain draws.
    key: []const u8 = "",
    /// An enum's choices as shown, in its order; a set's members.
    labels: []const []const u8 = &.{},
    /// The search keywords rex's docs give the setting.
    words: []const u8 = "",
    custom: Custom = .none,
};

/// How a key's type is drawn.
pub const Kind = enum { toggle, choice, count, points, slider, text, color, family, theme_slot, set, custom };

pub fn kindOf(comptime row: Row) Kind {
    if (row.custom != .none) return .custom;
    const T = config.Value(row.key);
    if (std.mem.eql(u8, row.key, "theme.light") or std.mem.eql(u8, row.key, "theme.dark")) return .theme_slot;
    return switch (@typeInfo(T)) {
        .bool => .toggle,
        .@"enum" => .choice,
        .int => .count,
        .optional => .text,
        .pointer => if (T == []const u8) .text else .family,
        .@"struct" => if (T == config.Points) .points else if (T == config.Thickness) .slider else if (T == config.SelectionColor) .color else .set,
        else => @compileError("no row for " ++ row.key),
    };
}

pub const rows = [_]Row{
    .{ .page = .general, .group = "App Version", .title = "Software Update", .words = "software update updates check now new newer version release available upgrade app version", .custom = .app_version },
    .{ .page = .general, .group = "Client Info", .title = "Label", .name = "Client Label", .subtitle = "Names this computer in client lists and for targeting it from rex commands.", .key = "label", .words = "client name label computer rex -C target" },
    .{ .page = .general, .group = "Client Info", .title = "Remote Control", .name = "Remote Control", .subtitle = "Let rex and other clients perform actions in this app.", .key = "remote_control", .words = "remote control other clients perform actions agents rex do" },

    .{ .page = .interface, .group = "Appearance", .title = "Color scheme", .name = "Color Scheme", .subtitle = "Follows the system appearance, or is always light or dark.", .key = "appearance.scheme", .labels = &.{ "Auto", "Light", "Dark" }, .words = "appearance light dark auto automatic system night mode colour setting preference" },
    .{ .page = .interface, .group = "Appearance", .title = "Tint with theme", .name = "Tint with Theme", .subtitle = "Apply the selected theme's colors to interface surfaces.", .key = "appearance.tint", .words = "tint theme colors colours palette themed blend use theme interface surfaces setting preference" },
    .{ .page = .interface, .group = "Tab icons", .title = "Show tab icons", .name = "Tab Icon Count", .subtitle = "How many of a tab's pane icons its row shows, from 0 to 3.", .key = "sidebar.tab_icons", .words = "show tab icons count number how many pane icons stack none hide setting preference" },
    .{ .page = .interface, .group = "Tab icons", .title = "Use color for tab icons", .name = "Tab Icon Color", .subtitle = "Draw each program's icon on its own colored tile: always, for each tab's focused pane, for the shown tab, or never (grey).", .key = "sidebar.icon_color", .labels = &.{ "Always", "For Active Panes", "For Active Tabs", "Never" }, .words = "use color colour tab icons tile always active panes tabs never grey monochrome setting preference" },
    .{ .page = .interface, .group = "Tab icons", .title = "Shell icon theme", .name = "Shell Icon Theme", .subtitle = "How a shell's icon is drawn: the terminal's own tile, grey in the theme's colors, or filled in the accent color.", .key = "sidebar.shell_icons", .labels = &.{ "Default", "Use Theme", "Use Theme Accent" }, .words = "shell icon theme terminal accent colour color default tile setting preference" },
    .{ .page = .interface, .group = "Toolbar", .title = "Toolbar layout", .key = "sidebar.layout", .labels = &.{ "Above", "Left" }, .words = "toolbar layout tab style orientation sidebar horizontal vertical above top left tab bar setting preference" },
    .{ .page = .interface, .group = "Toolbar", .title = "Toolbar behavior", .name = "Toolbar Behavior", .key = "sidebar.title_row", .labels = &.{ "Always Show", "Show on Hover", "Hidden" }, .words = "toolbar behavior title row header hide hover reveal always show tab bar setting preference" },
    .{ .page = .interface, .group = "Toolbar", .title = "Show Back and Forward buttons", .name = "Back and Forward Buttons", .key = "sidebar.back_forward_buttons", .words = "back forward buttons navigate history header toolbar browser arrows setting preference" },
    .{ .page = .interface, .group = "Panes", .title = "Pane style", .name = "Pane Style", .subtitle = "Choose Comfortable or Compact pane surfaces and spacing.", .key = "panes.style", .labels = &.{ "Comfortable", "Compact" }, .words = "compact comfortable pane density padding gaps spacing setting preference" },
    .{ .page = .interface, .group = "Panes", .title = "Pane header behavior", .name = "Pane Header Behavior", .subtitle = "Show the title and controls above each pane: Always show, Show on hover, or Hidden. Reveal Pane Header shows a hidden one.", .key = "panes.header", .labels = &.{ "Always show", "Show on hover", "Hidden" }, .words = "pane headers titles show hide always on hover hidden never floating setting preference" },
    .{ .page = .interface, .group = "Padding", .title = "Padding X", .name = "Padding X", .subtitle = "The space to the left and right of the terminal text, in pixels.", .key = "window.padding_x", .words = "horizontal padding x left right side inset margin gutter terminal pane setting preference" },
    .{ .page = .interface, .group = "Padding", .title = "Padding Y", .name = "Padding Y", .subtitle = "The space below the terminal text, and above it when pane headers are hidden, in pixels.", .key = "window.padding_y", .words = "vertical padding y top bottom inset margin terminal pane setting preference" },
    .{ .page = .interface, .group = "Padding", .title = "Fill with program colors", .name = "Padding Fill", .subtitle = "Let a full-screen program color the padding.", .key = "window.fill", .labels = &.{ "Off", "Automatic", "Always" }, .words = "padding color colour extend background edge cells window-padding-color full screen tui editor setting preference" },
    .{ .page = .interface, .group = "Padding", .title = "Include pane header", .name = "Pane Header Fill", .subtitle = "Color the pane header to match the program too, while the padding fills.", .key = "window.fill_header", .words = "match program backgrounds tint pane header color editor neovim vim blend setting preference" },
    .{ .page = .interface, .group = "Padding", .title = "Terminal anchoring", .name = "Terminal Anchoring", .subtitle = "Pins terminal text to the top or the bottom of each pane.", .key = "window.anchor", .labels = &.{ "Top", "Bottom" }, .words = "anchor terminal alignment grid gravity leftover row top bottom experimental setting preference" },
    .{ .page = .interface, .group = "Active Pane", .title = "Highlight active pane edges", .name = "Active Pane Highlight", .subtitle = "Highlight the edges of the focused pane, following focus.", .key = "panes.highlight", .words = "border outline focus ring active focused pane highlight edge indicator setting preference" },
    .{ .page = .interface, .group = "Active Pane", .title = "Highlight color", .name = "Active Pane Highlight Color", .subtitle = "Draw the highlight in the accent, a terminal palette color, or the terminal text color.", .key = "panes.highlight_color", .labels = &.{ "Accent", "Text", "Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White", "Bright black", "Bright red", "Bright green", "Bright yellow", "Bright blue", "Bright magenta", "Bright cyan", "Bright white" }, .words = "accent theme terminal text foreground border color focus ring swatch palette red blue green yellow cyan magenta setting preference" },
    .{ .page = .interface, .group = "Active Pane", .title = "Highlight opacity", .name = "Active Pane Highlight Opacity", .subtitle = "How strongly the highlight draws, from 0 to 100 percent. Inactive windows dim it further.", .key = "panes.highlight_opacity", .words = "opacity transparency alpha faint subtle strength border focus ring highlight setting preference" },
    .{ .page = .interface, .group = "Active Pane", .title = "Fade inactive panes", .name = "Inactive Pane Fade", .subtitle = "Fade unfocused panes' surfaces, content, both, or neither.", .key = "panes.fade", .labels = &.{ "Off", "Surface", "Content", "Both" }, .words = "dim opacity unfocused inactive surface content both neither off setting preference" },
    .{ .page = .interface, .group = "Active Pane", .title = "Fade panes for inactive windows", .name = "Inactive Window Fade", .subtitle = "Fade the panes of a window that isn't in front.", .key = "panes.fade_inactive_window", .words = "window inactive focus background window switch apps deactivation dim content setting preference" },
    .{ .page = .interface, .group = "Splits & Focus", .title = "Autobalance splits", .name = "Autobalance Splits", .subtitle = "Evenly resize a tab's panes when one opens or closes, keeping dividers you drag.", .key = "panes.autobalance", .words = "balance panes equalize even equal size new close split resize divider setting preference" },
    .{ .page = .interface, .group = "Splits & Focus", .title = "Focus follows mouse", .name = "Focus Follows Mouse", .subtitle = "Focus a pane by moving the pointer over it, without clicking.", .key = "panes.focus_follows_mouse", .words = "hover pointer cursor sloppy focus mouse active pane without clicking setting preference" },
    .{ .page = .interface, .group = "Floating Windows", .title = "Minimized floating windows", .name = "Minimized Window Corner", .subtitle = "The corner of a tab where minimized floating windows line up. Drag them to another corner to move them.", .key = "panes.minimized_corner", .labels = &.{ "Bottom Right", "Bottom Left", "Top Right", "Top Left" }, .words = "minimized floating windows corner line up chips stash drag setting preference" },
    .{ .page = .interface, .group = "Window", .title = "Sidebar text size", .name = "Sidebar Text Size", .key = "sidebar.text_size", .labels = &.{ "System", "11 px", "12 px", "13 px", "14 px", "15 px", "16 px", "17 px", "18 px", "19 px", "20 px" }, .words = "sidebar text size tab session title larger bigger row height follow system setting preference" },
    .{ .page = .interface, .group = "Window", .title = "Preserve width when resizing sidebar", .name = "Fixed Width When Toggling Sidebar", .key = "sidebar.preserve_width", .words = "keep preserve window width fixed size show hide toggle collapse sidebar resize panes setting preference" },
    .{ .page = .interface, .group = "Closing", .title = "Confirm before closing", .name = "Close Confirmation", .subtitle = "Automatic asks if a program is working or needs you.", .key = "closing.confirm", .labels = &.{ "Automatic", "Always", "Never" }, .words = "confirm close closing ask question warn automatic always never tab pane session setting preference" },
    .{ .page = .interface, .group = "Closing", .title = "Time limit", .name = "Undo Close Time Limit", .subtitle = "How long Undo Close works.", .key = "closing.time_limit", .labels = &.{ "Off", "10 seconds", "30 seconds", "1 minute", "2 minutes", "5 minutes", "10 minutes" }, .words = "undo close time limit reopen restore closed tab pane session hold seconds minutes setting preference" },
    .{ .page = .interface, .group = "Keyboard and Trackpad", .title = "Vim motions in list search fields", .name = "Vim Motions in List Search Fields", .subtitle = "Ctrl+J and Ctrl+K move the highlight in the command palette and pickers.", .key = "keyboard.vim_motions", .words = "vim motions ctrl j k highlight move list search field palette picker keys keyboard setting preference" },
    .{ .page = .interface, .group = "Animation", .title = "Animation style", .name = "Animation Style", .subtitle = "Choose Snappy, Natural, or Off for how the sidebar and panes show and hide. Off while the desktop reduces motion.", .key = "appearance.animation", .labels = &.{ "Snappy", "Natural", "Off" }, .words = "snappy natural off spring bounce motion disable animations instant speed pane split sidebar setting preference" },

    .{ .page = .themes, .group = "Light Mode", .title = "Light theme", .subtitle = "The theme used in the light appearance.", .key = "theme.light", .words = "light mode theme day bright colors colour scheme palette setting preference" },
    .{ .page = .themes, .group = "Light Mode", .title = "Use extended theme palette", .name = "Extended Light Theme Palette", .subtitle = "Generate colors 16 through 255 from this theme. Turn off to use the default xterm palette.", .key = "theme.light_extended", .words = "extended palette colors colours 16 255 xterm standard color cube grayscale light mode setting preference" },
    .{ .page = .themes, .group = "Dark Mode", .title = "Dark theme", .subtitle = "The theme used in the dark appearance.", .key = "theme.dark", .words = "dark mode theme night dim colors colour scheme palette setting preference" },
    .{ .page = .themes, .group = "Dark Mode", .title = "Use extended theme palette", .name = "Extended Dark Theme Palette", .subtitle = "Generate colors 16 through 255 from this theme. Turn off to use the default xterm palette.", .key = "theme.dark_extended", .words = "extended palette colors colours 16 255 xterm standard color cube grayscale dark mode setting preference" },
    .{ .page = .themes, .group = "Import Theme", .title = "Import a Ghostty or iTerm theme file", .subtitle = "Themes are matched to an appearance based on their background color.", .words = "theme import ghostty iterm file colour color scheme palette", .custom = .import_theme },

    .{ .page = .terminal, .group = "Typography", .title = "Terminal font", .name = "Terminal Font", .subtitle = "The terminal typeface. Any fonts after the first stay as the file lists them.", .key = "font.family", .words = "font family typeface monospace menlo typography setting preference" },
    .{ .page = .terminal, .group = "Typography", .title = "Font size", .name = "Terminal Font Size", .subtitle = "Terminal text size in points.", .key = "font.size", .words = "font size text size larger smaller points pt typography default setting preference" },
    .{ .page = .terminal, .group = "Typography", .title = "Font style", .name = "Terminal Font Style", .subtitle = "An installed face of the terminal font, such as Light or Book. Empty is the font's own.", .key = "font.style", .words = "font style face variant italic regular light medium semibold book setting preference" },
    .{ .page = .terminal, .group = "Typography", .title = "Font weight", .name = "Terminal Font Weight", .subtitle = "The stroke weight of a variable font, from 1 to 1000. Empty is the font's own.", .key = "font.weight", .words = "font weight stroke variable bold thin heavy typography" },
    .{ .page = .terminal, .group = "Typography", .title = "Line height", .name = "Line Height", .subtitle = "Space between terminal lines: +2 or -1 in pixels, or 20% in percent. Empty is none.", .key = "font.line_height", .words = "line height cell height spacing leading adjust-cell-height taller compact setting preference" },
    .{ .page = .terminal, .group = "Typography", .title = "Fallback fonts", .subtitle = "Used in order for characters the terminal font doesn't have.", .words = "fallback fonts missing characters glyphs symbols emoji nerd add font order typography", .custom = .fallback_fonts },
    .{ .page = .terminal, .group = "Advanced Font Settings", .title = "Character spacing", .name = "Character Spacing", .subtitle = "Tighten or widen terminal character spacing: +2 or -1 in pixels, or 20% in percent. Empty is none.", .key = "font.char_spacing", .words = "letter spacing kerning tracking cell width adjust-cell-width tighter wider pixels percent setting preference" },
    .{ .page = .terminal, .group = "Advanced Font Settings", .title = "Ligatures", .name = "Ligatures", .subtitle = "Join characters like -> and != into single symbols.", .key = "font.ligatures", .words = "font features calt liga arrows operators fira code jetbrains mono setting preference" },
    .{ .page = .terminal, .group = "Advanced Font Settings", .title = "Render bold and italic", .name = "Bold and Italic Text", .subtitle = "Draw bold and italic text, only one of them, or neither.", .key = "font.bold_italic", .labels = &.{ "Bold and italic", "Bold only", "Italic only", "Neither" }, .words = "font-style-bold font-style-italic disable bold italic upright both neither setting preference" },
    .{ .page = .terminal, .group = "Advanced Font Settings", .title = "Force bold and italic styles", .name = "Faux Bold and Italic", .subtitle = "Use faux bold and italic rendering for fonts without native styles.", .key = "font.synthesize", .words = "font-synthetic-style synthesize faux fake pseudo bold italic oblique slant missing pixel font setting preference" },
    .{ .page = .terminal, .group = "Advanced Font Settings", .title = "Font smoothing", .name = "Font Smoothing", .subtitle = "Smooth the edges of terminal text.", .key = "font.smoothing", .words = "antialiasing anti aliasing text rendering sharp font-thicken thicken setting preference" },
    .{ .page = .terminal, .group = "Colors", .title = "Improve text contrast", .name = "Improved Text Contrast", .subtitle = "Adjust low-contrast text against its background.", .key = "colors.improve_contrast", .words = "minimum contrast legibility accessibility unreadable faint pale ansi truecolor setting preference" },
    .{ .page = .terminal, .group = "Colors", .title = "Force theme palette for text", .name = "Theme Palette for Text", .subtitle = "Map RGB and extended text colors to the nearest theme color, then correct contrast.", .key = "colors.force_palette", .words = "force theme colors colours remap match palette ansi rgb truecolor 256 extended setting preference" },
    .{ .page = .terminal, .group = "Colors", .title = "Bold text uses bright colors", .name = "Bright Bold Text", .key = "colors.bold_bright", .labels = &.{ "Off", "Always", "Light themes", "Dark themes" }, .words = "bold is bright bold-is-bright bold-color ansi 16 palette colours light dark theme setting preference" },
    .{ .page = .terminal, .group = "Cursor", .title = "Cursor style", .name = "Cursor Style", .subtitle = "A block, bar, or underline cursor.", .key = "cursor.style", .labels = &.{ "Block", "Bar", "Underline" }, .words = "cursor shape beam caret block bar underline setting preference" },
    .{ .page = .terminal, .group = "Cursor", .title = "Blink speed", .name = "Cursor Blink Speed", .subtitle = "How fast the cursor blinks.", .key = "cursor.blink", .labels = &.{ "Off", "Slow", "Normal", "Fast", "Custom" }, .words = "blink flashing steady slow fast normal off custom cursor caret setting preference" },
    .{ .page = .terminal, .group = "Cursor", .title = "Blink interval", .name = "Cursor Blink Interval", .subtitle = "Used when Blink speed is Custom, in milliseconds.", .key = "cursor.blink_interval_ms", .words = "blink interval speed duration frequency milliseconds ms custom cursor setting preference" },
    .{ .page = .terminal, .group = "Cursor", .title = "Adjust thickness", .name = "Cursor Thickness", .key = "cursor.thickness", .words = "cursor thickness width height stroke adjust-cursor-thickness bar underline outline thin thick pixels slider setting preference" },
    .{ .page = .terminal, .group = "Cursor", .title = "Rounded corners", .name = "Rounded Cursor", .key = "cursor.rounded", .words = "cursor radius rounding square corners setting preference" },
    .{ .page = .terminal, .group = "Cursor", .title = "Smooth movement", .name = "Smooth Cursor Movement", .key = "cursor.smooth", .words = "smooth cursor movement glide slide animate animation motion caret setting preference" },
    .{ .page = .terminal, .group = "Cursor", .title = "Force style", .name = "Force Cursor Style", .subtitle = "Ignore application requests to change cursor shape.", .key = "cursor.force_style", .words = "override application ignore cursor shape requests setting preference" },
    .{ .page = .terminal, .group = "Cursor", .title = "Cursor shader", .name = "Cursor Shader", .subtitle = "Draw a trail when the cursor moves. Off while the desktop reduces motion.", .key = "cursor.shader", .labels = &.{ "Off", "Stretch", "Glow", "Sparks" }, .words = "cursor trail effect animation shader stretch glow sparks setting preference" },
    .{ .page = .terminal, .group = "Keyboard", .title = "Show key sequence hints", .name = "Key Sequence Hints", .subtitle = "Show the keys that can come next after the first key of a sequence, such as a tmux-style prefix.", .key = "keyboard.sequence_hints", .words = "which-key which key prefix leader chord key sequence popup overlay pill setting preference" },
    .{ .page = .terminal, .group = "Resizing", .title = "Smooth terminal resizing", .name = "Smooth Terminal Resizing", .subtitle = "Keep text at its size while a pane resizes.", .key = "resizing.smooth", .words = "smooth resize reflow jitter glitch jump flicker live resize rewrap setting preference" },
    .{ .page = .terminal, .group = "Selection", .title = "Copy on selection", .name = "Copy on Selection", .subtitle = "Automatically copy selected terminal text to the clipboard.", .key = "selection.copy_on_select", .words = "automatic copy clipboard selection mouse setting preference" },
    .{ .page = .terminal, .group = "Selection", .title = "Play animation on copy", .name = "Copy Animation", .subtitle = "Shine across the selection to confirm each copy.", .key = "selection.animate", .words = "shine highlight sheen glint pulse effect feedback motion copy selection setting preference" },
    .{ .page = .terminal, .group = "Selection", .title = "Selection foreground", .name = "Selection Foreground", .subtitle = "The text color inside a selection: theme, or a color such as #RRGGBB.", .key = "selection.foreground", .words = "selection foreground text color colour contrast setting preference" },
    .{ .page = .terminal, .group = "Selection", .title = "Selection background", .name = "Selection Background", .subtitle = "The fill color behind selected text: theme, or a color such as #RRGGBB.", .key = "selection.background", .words = "selection background highlight color colour fill setting preference" },
    .{ .page = .terminal, .group = "Selection", .title = "Rounded corners", .name = "Rounded Selection Corners", .subtitle = "Round the corners of terminal text selections.", .key = "selection.rounded", .words = "selection radius rounding square corners setting preference" },
    .{ .page = .terminal, .group = "Links", .title = "Links that open apps", .name = "Links That Open Apps", .subtitle = "Ask before, always, or never open links such as ssh:// that launch another app.", .key = "links.open_apps", .labels = &.{ "Ask First", "Always Open", "Never Open" }, .words = "ask first before opening always never open confirm prompt allow block custom scheme ssh vscode setting preference" },
    .{ .page = .terminal, .group = "Links", .title = "Trusted links", .subtitle = "The link schemes Always Open trusted, each with the app that opens it.", .words = "trusted links schemes always open apps remove ssh mailto forget allow", .custom = .trusted_links },
    .{ .page = .terminal, .group = "Insert Path", .title = "Show recently used paths", .name = "Recently Used Paths", .key = "insert_path.recent", .words = "recents recent files history mru frequent insert path browser setting preference" },
    .{ .page = .terminal, .group = "Titles", .title = "Prefer generated titles", .name = "Generated Titles", .subtitle = "Show the running program and its directory instead of titles that shells set.", .key = "titles.prefer_generated", .words = "shell title generated program process name directory ignore shell titles tab pane setting preference" },
    .{ .page = .terminal, .group = "New Sessions", .title = "Default folder", .name = "Default Folder", .subtitle = "Where new sessions start.", .key = "terminal.default_folder", .words = "default folder directory new session start cwd working home setting preference" },
    .{ .page = .terminal, .group = "Shell", .title = "Startup command", .name = "Startup Command", .subtitle = "What new terminals on this computer run. Empty is your login shell.", .key = "terminal.startup_command", .words = "shell zsh bash fish executable arguments launch startup login command setting preference" },

    .{ .page = .shortcuts, .group = "Shortcuts", .title = "Shortcuts", .subtitle = "Record a key for any action, or search for a key to see everything bound to it.", .words = "shortcut shortcuts key keys keybinding binding bindings chord hotkey record rebind change reset lua filter", .custom = .shortcuts },

    .{ .page = .integrations, .group = "Coding Agents", .title = "Integrate with available agents", .subtitle = "Installs a Rex skill and session hooks for Claude Code, Codex, OpenCode and Pi.", .words = "integrations integrate agents coding claude code codex opencode pi skill hooks setup install rex skill remove status let agents name sessions label task naming agent behavior", .custom = .integrations },

    .{ .page = .notifications, .group = "In-App Notifications", .title = "Notification position", .name = "Notification Position", .subtitle = "Where floating notifications appear in the window.", .key = "notifications.position", .labels = &.{ "Top Left", "Top Center", "Top Right", "Bottom Left", "Bottom Center", "Bottom Right" }, .words = "in-app notifications placement banner location anchor top bottom left center right setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Show activity in tabs", .name = "Activity in Tabs", .subtitle = "Show working dots, progress pies, and needs-attention dots and messages on tabs.", .key = "notifications.tabs", .words = "program status tab indicators working dots progress pie needs attention badge agent setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Include idle processes in activity", .name = "Idle Processes in Activity", .subtitle = "Keep tabs whose programs report that they're idle in the Activity filter, even after you've seen them.", .key = "notifications.idle", .words = "idle processes agents ready activity filter popup keep show setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Show system notifications", .name = "System Notifications", .subtitle = "Send a desktop notification when a program reports a status while nom is in the background.", .key = "notifications.system", .words = "program agent background notifications notify when done blocked setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Badge the app icon", .name = "App Icon Badge", .subtitle = "Show how many tabs have a program that's blocked, failed, or finished that you haven't seen (Rex.app's Badge Dock icon).", .key = "notifications.badge", .words = "dock badge count app icon unread red badge program activity setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Play sounds", .name = "Activity Sounds", .subtitle = "Play a sound when a program in a tab is blocked, reports an error, or finishes.", .key = "notifications.sounds", .words = "sound audio play chime beep blocked error finished done setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Sound volume", .name = "Activity Sound Volume", .subtitle = "How loud the sounds play, from 0 to 100.", .key = "notifications.volume", .words = "sound volume loud quiet slider audio setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Animate blocked tabs", .name = "Blocked Tab Animation", .subtitle = "Bounce the icon and scroll the message on tabs whose program is blocked or failed. Turn it off to keep only the badge.", .key = "notifications.animate", .words = "animate bounce hop scroll marquee message blocked failed tabs motion animation setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Notification rate limit", .name = "Notification Rate Limit", .subtitle = "At most one notification per block in this many milliseconds.", .key = "notifications.throttle_ms", .words = "throttle rate limit notification interval milliseconds ms flood spam setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Working", .name = "Working Status Activity", .subtitle = "Where programs that are working show.", .key = "notifications.working", .labels = &.{ "Tab indicators", "Notifications", "Badge", "Sound" }, .words = "working status busy progress running spinner program activity enable disable setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Blocked", .name = "Blocked Status Activity", .subtitle = "Where programs waiting for you show.", .key = "notifications.blocked", .labels = &.{ "Tab indicators", "Notifications", "Badge", "Sound" }, .words = "blocked status waiting question permission approval program activity enable disable setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Error", .name = "Error Status Activity", .subtitle = "Where programs reporting errors show.", .key = "notifications.error", .labels = &.{ "Tab indicators", "Notifications", "Badge", "Sound" }, .words = "error status failed failure program activity enable disable setting preference" },
    .{ .page = .notifications, .group = "Program Activity", .title = "Done", .name = "Done Status Activity", .subtitle = "Where programs that finish show.", .key = "notifications.done", .labels = &.{ "Tab indicators", "Notifications", "Badge", "Sound" }, .words = "done status finished complete success program activity enable disable setting preference" },
    .{ .page = .server, .group = "Rex Server", .title = "Rex Server", .subtitle = "How long the Rex Server on this computer has run, its version, and Stop and Restart.", .words = "server rex local running uptime how long version api revision stop server restart server exit exits when empty update installed", .custom = .server },
    .{ .page = .remote_hosts, .group = "Hosts", .title = "Remote Hosts", .subtitle = "The hosts rex lists, in the order the sidebar shows them.", .words = "remote hosts reorder order drag retry connect edit host address couldn't connect disconnected add remote host servers", .custom = .remote_hosts },
    .{ .page = .remote_hosts, .group = "SSH", .title = "SSH agent socket", .name = "SSH Agent Socket", .subtitle = "Where ssh finds keys for ssh:// hosts. Empty uses the session\u{2019}s agent.", .key = "ssh.agent_socket", .words = "ssh agent socket SSH_AUTH_SOCK keys ssh-add setting preference" },
    .{ .page = .notifications, .group = "System Notifications", .title = "Terminal notifications", .name = "Terminal Notifications", .subtitle = "Let programs send desktop notifications with OSC 9 or OSC 777.", .key = "notifications.terminal", .words = "osc 9 osc 777 desktop notification notify-send native programs escape sequence setting preference" },
    .{ .page = .diagnostics, .group = "Performance", .title = "Performance", .words = "diagnostics performance slow freeze froze hang lag latency cpu disk busy rex server host not answering", .custom = .diagnostics },
};

// Every row's key names a setting, and an enum's labels are one per value: a
// misspelled key or a missing label fails the build.
comptime {
    @setEvalBranchQuota(100_000);
    for (rows) |row| if (row.key.len > 0) {
        const T = config.Value(row.key);
        const choices = switch (kindOf(row)) {
            .choice => std.meta.fieldNames(T).len,
            .set => std.meta.fieldNames(config.Where).len,
            else => 0,
        };
        if (row.labels.len != choices) @compileError("the labels of " ++ row.key ++ " are not one per choice");
    };
}

pub const To = union(enum) { on: bool, choice: usize, member: struct { at: usize, on: bool }, typed: []const u8 };

pub const Pick = struct { row: usize, to: ?To = null };

pub const Step = union(enum) { values: lists.Picks, typed: []const u8, settings };

pub fn checked(comptime row: Row) bool {
    return std.mem.eql(u8, row.key, "terminal.default_folder") or std.mem.eql(u8, row.key, "terminal.startup_command");
}

fn askedInSettings(comptime row: Row) bool {
    return kindOf(row) == .family or checked(row);
}

pub fn commands(a: std.mem.Allocator, cfg: *const config.Config) !lists.Picks {
    @setEvalBranchQuota(100_000);
    var items: std.ArrayList(palette.Item) = .empty;
    var targets: std.ArrayList(lists.Pick) = .empty;
    inline for (rows, 0..) |row, i| if (comptime row.name.len > 0) {
        const switches = comptime kindOf(row) == .toggle;
        const on = if (switches) config.get(row.key, cfg) else false;
        const title: []const u8 = if (switches) (if (on) "Disable " ++ row.name else "Enable " ++ row.name) else "Change " ++ row.name ++ comptime if (askedInSettings(row)) "\u{2026}" else "";
        try items.append(a, .{ .title = title, .words = row.words, .setting = if (switches) .flips else .asks, .opens = comptime !switches and !askedInSettings(row) });
        try targets.append(a, .{ .setting = .{ .row = i, .to = if (switches) .{ .on = !on } else null } });
    };
    return .{ .items = items.items, .targets = targets.items };
}

pub fn step(a: std.mem.Allocator, cfg: *const config.Config, at: usize) !Step {
    @setEvalBranchQuota(100_000);
    inline for (rows, 0..) |row, i| if (comptime row.name.len > 0) if (i == at) {
        if (comptime askedInSettings(row)) return .settings;
        const held = config.get(row.key, cfg);
        const kind = comptime kindOf(row);
        if (kind != .choice and kind != .set) return .{ .typed = textOf(@TypeOf(held), held, try a.alloc(u8, 1100)) };
        const items = try a.alloc(palette.Item, row.labels.len);
        const targets = try a.alloc(lists.Pick, row.labels.len);
        const ticks = try a.alloc(bool, row.labels.len);
        for (row.labels, items, targets, ticks, 0..) |label, *item, *target, *tick, n| {
            tick.* = if (kind == .set) held.has(@fromBackingInt(@intCast(n))) else @backingInt(held) == n;
            item.* = .{ .title = label };
            target.* = .{ .setting = .{ .row = at, .to = if (kind == .set) .{ .member = .{ .at = n, .on = !tick.* } } else .{ .choice = n } } };
        }
        return .{ .values = .{ .items = items, .targets = targets, .ticks = ticks } };
    };
    unreachable;
}

pub fn problem(at: usize, typed: []const u8) ?[]const u8 {
    @setEvalBranchQuota(100_000);
    inline for (rows, 0..) |row, i| if (comptime row.name.len > 0 and !askedInSettings(row)) if (i == at) {
        var buf: [8192]u8 = undefined;
        var fixed: std.heap.FixedBufferAllocator = .init(&buf);
        const T = config.Value(row.key);
        const fits = if (written(fixed.allocator(), row.key, typed) catch return comptime config.wanted(row.key)) |text| config.reads(row.key, text, fixed.allocator()) else T == []const u8 or @typeInfo(T) == .optional;
        return if (fits) null else comptime config.wanted(row.key);
    };
    unreachable;
}

pub fn edit(a: std.mem.Allocator, held: *const config.Loaded, at: usize, to: To) ![]u8 {
    @setEvalBranchQuota(100_000);
    inline for (rows, 0..) |row, i| if (comptime row.name.len > 0 and !askedInSettings(row)) if (i == at) {
        switch (comptime kindOf(row)) {
            .toggle => return config.edit(a, held.source, row.key, to.on),
            .choice => return config.edit(a, held.source, row.key, @fromBackingInt(@intCast(to.choice))),
            .set => {
                var value = config.get(row.key, &held.config);
                value.set.setPresent(@fromBackingInt(@intCast(to.member.at)), to.member.on);
                return config.edit(a, held.source, row.key, value);
            },
            else => return config.editRaw(a, held.source, row.key, try written(a, row.key, to.typed)),
        }
    };
    unreachable;
}

pub fn written(a: std.mem.Allocator, comptime key: []const u8, typed: []const u8) error{OutOfMemory}!?[]const u8 {
    const T = config.Value(key);
    const text = std.mem.trim(u8, typed, " \t");
    if (text.len == 0) return null;
    if (T != []const u8 and T != ?[]const u8 and T != config.SelectionColor) return text;
    var out: std.Io.Writer.Allocating = .init(a);
    config.format([]const u8, if (T == config.SelectionColor and std.ascii.eqlIgnoreCase(text, "theme")) "theme" else text, &out.writer) catch return error.OutOfMemory;
    return out.written();
}

pub fn textOf(comptime T: type, value: T, buf: []u8) []const u8 {
    if (T == []const u8) return value;
    if (T == ?[]const u8) return value orelse "";
    if (@typeInfo(T) == .optional and value == null) return "";
    if (T == config.SelectionColor) return if (value.rgb) |rgb| std.fmt.bufPrint(buf, "#{x:0>6}", .{rgb}) catch "" else "theme";
    var w: std.Io.Writer = .fixed(buf);
    config.format(T, value, &w) catch return "";
    return w.buffered();
}

pub const Hit = struct { row: u16, score: u32 };

/// The rows a query finds, best first, at most out.len. The title counts
/// double, fuzzily; the group, the page and the words from rex's docs are
/// matched as typed.
pub fn search(query: []const u8, out: []Hit) []Hit {
    var n: usize = 0;
    for (rows, 0..) |row, i| {
        var best: u32 = 0;
        if (palette.score(query, row.title)) |s| best = 2 * s;
        inline for (.{ row.group, pageTitle(row.page), row.words }) |text| if (query.len > 0 and std.ascii.findIgnoreCase(text, query) != null) {
            best = @max(best, @as(u32, @intCast(query.len)));
        };
        if (best == 0) continue;
        var at = n;
        // Insertion: better first, the earlier row ahead on a tie.
        while (at > 0 and out[at - 1].score < best) at -= 1;
        if (at >= out.len) continue;
        if (n < out.len) n += 1;
        std.mem.copyBackwards(Hit, out[at + 1 .. n], out[at .. n - 1]);
        out[at] = .{ .row = @intCast(i), .score = best };
    }
    return out[0..n];
}

test "every row has a title and a page that holds it, and a key's kind follows its type; the palette names each setting once, but a theme slot, the toolbar's layout and a row a page draws, lists a switch by what Return does and the rest by what it changes, and a setting set from it is written as config.toml holds it, its next step showing the new value" {
    @setEvalBranchQuota(100_000);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var names: std.StringHashMapUnmanaged(void) = .empty;
    var seen = std.EnumSet(Page).empty;
    inline for (rows) |row| {
        try std.testing.expect(row.title.len > 0 and row.group.len > 0);
        seen.insert(row.page);
        const kind = comptime kindOf(row);
        if (row.key.len == 0) try std.testing.expect(kind == .custom);
        errdefer std.debug.print("{s} {s}\n", .{ row.key, row.title });
        try std.testing.expectEqual(kind == .custom or kind == .theme_slot or std.mem.eql(u8, row.key, "sidebar.layout"), row.name.len == 0);
        if (row.name.len > 0) try std.testing.expect(!(try names.getOrPut(a, row.name)).found_existing);
    }
    const Shown = struct {
        fn as(mem: std.mem.Allocator, cfg: *const config.Config, at: usize) ![]const u8 {
            const listed = try commands(mem, cfg);
            const n = for (listed.targets, 0..) |target, n| {
                if (target.setting.row == at) break n;
            } else return error.TestNotListed;
            if (listed.targets[n].setting.to != null) return listed.items[n].title;
            var held: std.ArrayList(u8) = .empty;
            switch (try step(mem, cfg, at)) {
                .settings => return error.TestAskedInSettings,
                .typed => |text| try held.appendSlice(mem, text),
                .values => |values| for (values.items, values.ticks) |item, ticked| if (ticked) {
                    if (held.items.len > 0) try held.appendSlice(mem, ", ");
                    try held.appendSlice(mem, item.title);
                },
            }
            return std.fmt.allocPrint(mem, "{s}: {s}", .{ listed.items[n].title, held.items });
        }
    };
    const defaults = try config.parse(a, "");
    const all = try commands(a, &defaults.config);
    for (all.items, all.targets) |item, target| {
        errdefer std.debug.print("{s}\n", .{item.title});
        try std.testing.expectEqual(target.setting.to != null, item.setting.? == .flips);
        try std.testing.expectEqual(target.setting.to == null and !std.mem.endsWith(u8, item.title, "\u{2026}"), item.opens);
    }
    const Set = struct { key: []const u8, before: []const u8, to: To, saved: []const u8, after: []const u8 };
    for ([_]Set{
        .{ .key = "cursor.rounded", .before = "Enable Rounded Cursor", .to = .{ .on = true }, .saved = "[cursor]\nrounded = true\n", .after = "Disable Rounded Cursor" },
        .{ .key = "cursor.shader", .before = "Change Cursor Shader: Off", .to = .{ .choice = 2 }, .saved = "[cursor]\nshader = \"glow\"\n", .after = "Change Cursor Shader: Glow" },
        .{ .key = "notifications.working", .before = "Change Working Status Activity: Tab indicators", .to = .{ .member = .{ .at = 3, .on = true } }, .saved = "[notifications]\nworking = [\"tabs\", \"sound\"]\n", .after = "Change Working Status Activity: Tab indicators, Sound" },
        .{ .key = "window.padding_x", .before = "Change Padding X: 10", .to = .{ .typed = " 12 " }, .saved = "[window]\npadding-x = 12\n", .after = "Change Padding X: 12" },
        .{ .key = "selection.foreground", .before = "Change Selection Foreground: theme", .to = .{ .typed = "#1E90FF" }, .saved = "[selection]\nforeground = \"#1E90FF\"\n", .after = "Change Selection Foreground: #1e90ff" },
        .{ .key = "label", .before = "Change Client Label: ", .to = .{ .typed = "studio" }, .saved = "label = \"studio\"\n", .after = "Change Client Label: studio" },
    }) |set| {
        errdefer std.debug.print("{s}\n", .{set.key});
        const at = fixture.rowOf(set.key);
        try std.testing.expectEqualStrings(set.before, try Shown.as(a, &defaults.config, at));
        const saved = try edit(a, &defaults, at, set.to);
        try std.testing.expectEqualStrings(set.saved, saved);
        try std.testing.expectEqualStrings(set.after, try Shown.as(a, &(try config.parse(a, saved)).config, at));
    }
    const labelled = try config.parse(a, "label = \"studio\"\n");
    try std.testing.expectEqualStrings("", try edit(a, &labelled, fixture.rowOf("label"), .{ .typed = "" }));
    for ([_][]const u8{ "font.family", "terminal.default_folder", "terminal.startup_command" }) |key| try std.testing.expectEqual(Step.settings, try step(a, &defaults.config, fixture.rowOf(key)));
    try std.testing.expect(seen.contains(.general) and seen.contains(.interface) and seen.contains(.themes) and seen.contains(.terminal) and seen.contains(.notifications));
    // The pages a domain draws itself are found by search as any row is.
    try std.testing.expect(seen.contains(.server) and seen.contains(.remote_hosts) and seen.contains(.shortcuts));
    try std.testing.expectEqual(Kind.toggle, comptime kindOf(fixture.rowFor("remote_control")));
    try std.testing.expectEqual(Kind.theme_slot, comptime kindOf(fixture.rowFor("theme.light")));
    try std.testing.expectEqual(Kind.count, comptime kindOf(fixture.rowFor("panes.highlight_opacity")));
    try std.testing.expectEqual(Kind.toggle, comptime kindOf(fixture.rowFor("resizing.smooth")));
    try std.testing.expectEqual(Kind.slider, comptime kindOf(fixture.rowFor("cursor.thickness")));
    try std.testing.expectEqual(Kind.text, comptime kindOf(fixture.rowFor("terminal.default_folder")));
    try std.testing.expectEqual(Kind.text, comptime kindOf(fixture.rowFor("terminal.startup_command")));
}

test "search finds a setting by its title, its group, its page or Rex.app's words, best first" {
    var buf: [50]Hit = undefined;
    const contrast = search("contrast", &buf);
    try std.testing.expect(contrast.len >= 1);
    try std.testing.expectEqualStrings("Improve text contrast", rows[contrast[0].row].title);
    const font = search("font", &buf);
    var terminal_font: ?usize = null;
    var smoothing: ?usize = null;
    for (font, 0..) |hit, i| {
        if (std.mem.eql(u8, rows[hit.row].title, "Terminal font")) terminal_font = i;
        if (std.mem.eql(u8, rows[hit.row].title, "Font smoothing")) smoothing = i;
    }
    try std.testing.expect(terminal_font.? < smoothing.?);
    // The group and the words reach a row whose title doesn't hold the query.
    const cursor = search("cursor", &buf);
    try std.testing.expectEqualStrings("Cursor style", rows[cursor[0].row].title);
    const bold = search("bold is bright", &buf);
    try std.testing.expectEqualStrings("colors.bold_bright", if (bold.len > 0) rows[bold[0].row].key else "");
    const recent = search("mru", &buf);
    try std.testing.expectEqualStrings("insert_path.recent", if (recent.len > 0) rows[recent[0].row].key else "");
    const rounded = search("Rounded corners", &buf);
    try std.testing.expectEqualStrings("cursor.rounded", rows[rounded[0].row].key);
    try std.testing.expectEqualStrings("selection.rounded", rows[rounded[1].row].key);
    const trail = search("cursor trail", &buf);
    try std.testing.expectEqualStrings("cursor.shader", if (trail.len > 0) rows[trail[0].row].key else "");
    const typography = search("typography", &buf);
    try std.testing.expect(typography.len >= 5);
    // The pages connection draws: by their words, not only their titles.
    var found: [8]Hit = undefined;
    const stop = search("stop server", &found);
    try std.testing.expect(stop.len >= 1 and rows[stop[0].row].custom == .server);
    const agent = search("SSH_AUTH_SOCK", &found);
    try std.testing.expectEqualStrings("ssh.agent_socket", if (agent.len > 0) rows[agent[0].row].key else "");
    const retry = search("retry", &found);
    try std.testing.expect(retry.len >= 1 and rows[retry[0].row].custom == .remote_hosts);
    const rebind = search("rebind", &found);
    try std.testing.expect(rebind.len >= 1 and rows[rebind[0].row].custom == .shortcuts);
    const slow = search("slow", &found);
    try std.testing.expect(for (slow) |hit| {
        if (rows[hit.row].custom == .diagnostics) break true;
    } else false);
    const jitter = search("jitter", &found);
    try std.testing.expectEqualStrings("Smooth terminal resizing", rows[jitter[0].row].title);
    try std.testing.expectEqualStrings("keyboard.sequence_hints", rows[jitter[0].row - 1].key);
    const folder = search("default folder", &found);
    try std.testing.expectEqualStrings("terminal.default_folder", if (folder.len > 0) rows[folder[0].row].key else "");
    const zsh = search("zsh", &found);
    try std.testing.expectEqualStrings("terminal.startup_command", if (zsh.len > 0) rows[zsh[0].row].key else "");
    const toolbar = search("orientation", &found);
    try std.testing.expectEqualStrings("sidebar.layout", if (toolbar.len > 0) rows[toolbar[0].row].key else "");
    const update_hits = search("software update", &found);
    try std.testing.expectEqual(Custom.app_version, if (update_hits.len > 0) rows[update_hits[0].row].custom else Custom.none);
    try std.testing.expectEqual(@as(usize, 0), search("zzz", &buf).len);
    try std.testing.expectEqual(@as(usize, 0), search("", &buf).len);
    // A short buffer keeps the best.
    var few: [2]Hit = undefined;
    try std.testing.expectEqual(@as(usize, 2), search("font", &few).len);
    try std.testing.expectEqual(font[0].row, search("font", &few)[0].row);
}
