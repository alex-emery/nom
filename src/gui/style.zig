//! The chrome's look: CSS from the theme's chrome palette, the sidebar's text size, the active pane highlight's colour, an inactive pane's two opacities and the length of nom's fades, the classes a box or the hover card fades in by, and nom's icons.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const theme = @import("../desk/theme.zig");
const marquee = @import("../desk/marquee.zig");
const nom_icons = @import("nom_icons.zig");
const pane_paint = @import("../desk/pane_paint.zig");

pub const Style = struct {
    pub const Look = struct {
        palette: theme.ChromePalette,
        tint: bool,
        terminal: u24,
        sidebar_px: u8,
        highlight: pane_paint.Highlight,
        inactive_content: u8,
        inactive_surface: u8,
        motion_ms: u32,
    };

    provider: *c.GtkCssProvider,
    last: ?Look = null,

    pub fn init(window: *c.GtkWidget) Style {
        const display = c.gtk_widget_get_display(window).?;
        nom_icons.ensureIcons(display) catch |err| std.log.warn("nom's icons are not in the icon theme: {s}", .{@errorName(err)});
        const provider = c.gtk_css_provider_new().?;
        c.gtk_widget_add_css_class(window, "nom");
        c.gtk_style_context_add_provider_for_display(display, @ptrCast(provider), c.GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
        return .{ .provider = provider };
    }

    pub fn deinit(self: *Style, display: *c.GdkDisplay) void {
        c.gtk_style_context_remove_provider_for_display(display, @ptrCast(self.provider));
        g.unref(self.provider);
    }

    pub fn apply(self: *Style, look: Look) void {
        if (std.meta.eql(self.last, look)) return;
        const text = css(std.heap.c_allocator, look) catch return;
        defer std.heap.c_allocator.free(text);
        c.gtk_css_provider_load_from_string(self.provider, text.ptr);
        self.last = look;
    }
};

pub fn fadeIn(widget: *c.GtkWidget, on: bool) void {
    const again = c.gtk_widget_has_css_class(widget, "nom-appear") != 0;
    g.setClass(widget, "nom-appear", on and !again);
    g.setClass(widget, "nom-reappear", on and again);
}

/// The size of the sidebar's text in pixels: `setting` when [sidebar]
/// text-size sets one, else the desktop's interface font, whose points are
/// 96/72 pixels each on Linux.
pub fn sidebarPixels(setting: u8) u8 {
    if (setting != 0) return setting;
    var name: ?[*:0]u8 = null;
    c.g_object_get(@ptrCast(c.gtk_settings_get_default()), "gtk-font-name", &name, @as(?*anyopaque, null));
    defer c.g_free(name);
    const font = c.pango_font_description_from_string(name orelse return 14) orelse return 14;
    defer c.pango_font_description_free(font);
    const size: f64 = @floatFromInt(c.pango_font_description_get_size(font));
    if (size <= 0) return 14;
    const px = if (c.pango_font_description_get_size_is_absolute(font) != 0) size / c.PANGO_SCALE else size / c.PANGO_SCALE * 96.0 / 72.0;
    return @intFromFloat(std.math.clamp(@round(px), 8, 40));
}

const ease_out = "cubic-bezier(0.215, 0.61, 0.355, 1)";

fn fraction(percent: u8) f32 {
    return @as(f32, @floatFromInt(percent)) / 100;
}

fn css(a: std.mem.Allocator, look: Style.Look) ![:0]u8 {
    const palette = look.palette;
    const rules = try std.fmt.allocPrint(a,
        \\window.nom {{
        \\  background-color: #{[sidebar]x:0>6};
        \\  color: #{[text]x:0>6};
        \\  font-size: 14px;
        \\  font-weight: 500;
        \\}}
        \\.nom-drop-target {{ box-shadow: inset 0 2px 0 0 var(--accent-bg-color); }}
        \\.nom-theme-card {{ color: var(--accent-bg-color); }}
        \\.nom-app-version-last {{ margin-top: -2px; }}
        \\window.nom .nom-pane {{
        \\  border: 1px solid mix(#{[border]x:0>6}, #{[text]x:0>6}, 0.06);
        \\  border-radius: 8px;
        \\}}
        \\window.nom .nom-palette {{
        \\  background-color: #{[panel]x:0>6};
        \\  color: #{[text]x:0>6};
        \\  border: 1px solid #{[border]x:0>6};
        \\  border-radius: 10px;
        \\  padding: 8px;
        \\  box-shadow: 0 8px 28px alpha(black, 0.30);
        \\}}
        \\window.nom .nom-palette entry {{ background-color: #{[raised]x:0>6}; outline: none; border-radius: 6px; }}
        \\window.nom .nom-signing-in entry {{ background-color: alpha(#{[raised]x:0>6}, 0.50); }}
        \\window.nom .nom-signing-in entry text {{ caret-color: transparent; }}
        \\window.nom .nom-signing-in row:disabled {{ --disabled-opacity: 45%; }}
        \\window.nom .nom-palette-spinner {{ color: #{[muted]x:0>6}; }}
        \\window.nom .nom-palette entry image,
        \\window.nom .nom-palette entry placeholder {{ color: #{[muted]x:0>6}; opacity: 1; }}
        \\window.nom .nom-palette-chip {{ background-color: alpha(#{[text]x:0>6}, 0.10); border-radius: 6px; padding: 2px 8px; font-weight: bold; }}
        \\window.nom .nom-palette-detail, window.nom .nom-palette-heading, window.nom .nom-palette-heading-icon, window.nom .nom-palette-count {{ color: #{[muted]x:0>6}; font-size: 12px; }}
        \\window.nom .nom-palette-note scrollbar slider {{ min-height: 12px; }}
        \\window.nom .nom-palette-heading {{ padding: 8px 8px 2px; font-weight: bold; }}
        \\window.nom .nom-palette-heading-icon {{ padding: 8px 0 2px 8px; }}
        \\window.nom .nom-palette-segment-on {{ background-color: alpha(#{[text]x:0>6}, 0.10); }}
        \\window.nom .nom-palette-footer {{ border-top: 1px solid #{[border]x:0>6}; padding: 6px 8px 0; }}
        \\window.nom .nom-palette-confirm {{ font-weight: bold; }}
        \\window.nom .nom-palette list {{ background: transparent; }}
        \\window.nom .nom-palette separator {{ background-color: #{[border]x:0>6}; }}
        \\window.nom .nom-palette row {{ border-radius: 6px; padding: 4px 8px; }}
        \\window.nom .nom-palette row:selected {{ background-color: alpha(#{[focus]x:0>6}, 0.20); color: #{[text]x:0>6}; }}
        \\window.nom .nom-palette-chord,
        \\window.nom .nom-palette-key {{ color: #{[muted]x:0>6}; font-size: 12px; }}
        \\window.nom .nom-palette-key {{ padding: 0 7px; border: 1px solid #{[raised_line]x:0>6}; border-radius: 4px; }}
        \\window.nom .nom-palette-key + .nom-palette-count {{ margin-left: 10px; }}
        \\window.nom .nom-palette-dot {{ color: #{[attention]x:0>6}; font-size: 9px; }}
        \\window.nom .nom-ask {{ margin: 6px; padding: 4px 8px; border-radius: 8px; background-color: #{[surface]x:0>6}; border: 1px solid #{[border]x:0>6}; }}
        \\window.nom .nom-floating {{
        \\  box-shadow: 0 6px 18px alpha(black, 0.18);
        \\}}
        \\window.nom .nom-handle-line {{ background-color: #{[border]x:0>6}; opacity: 0; }}
        \\window.nom .nom-compact .nom-handle-line {{ opacity: 1; }}
        \\window.nom .nom-compact .nom-pane:not(.nom-floating) {{ border-color: transparent; border-radius: 0; }}
        \\window.nom .nom-compact .nom-pane:not(.nom-floating) .nom-pane-title {{ border-radius: 0; }}
        \\window.nom .nom-pane-screen:drop(active) {{ outline: 2px solid #{[focus]x:0>6}; outline-offset: -2px; border-radius: 0 0 7px 7px; }}
        \\window.nom .nom-compact .nom-pane:not(.nom-floating) .nom-pane-screen:drop(active) {{ border-radius: 0; }}
        \\window.nom .nom-highlight .nom-pane.nom-pane-focused {{ border-color: alpha(#{[highlight]x:0>6}, {[highlight_on]d:.2}); }}
        \\window.nom:backdrop .nom-highlight .nom-pane.nom-pane-focused {{ border-color: alpha(#{[highlight]x:0>6}, {[highlight_off]d:.2}); }}
        \\window.nom .nom-pane-buttons {{ margin-right: 8px; opacity: 0; }}
        \\window.nom .nom-pane-focused .nom-pane-buttons,
        \\window.nom .nom-pane-titlebar:hover .nom-pane-buttons {{ opacity: 1; }}
        \\window.nom .nom-pane-handle {{ opacity: 0; }}
        \\window.nom .nom-pane-title-pill:hover .nom-movable > image:not(.nom-pane-handle) {{ opacity: 0; }}
        \\window.nom .nom-pane-title-pill:hover .nom-pane-handle {{ opacity: 1; }}
        \\window.nom .nom-drop-zone {{ background-color: alpha(#{[accent]x:0>6}, 0.25); border: 2px solid #{[accent]x:0>6}; border-radius: 6px; }}
        \\window.nom .nom-carry, dnd .nom-carry {{
        \\  padding: 4px 12px 4px 10px;
        \\  border-radius: 999px;
        \\  background-color: #{[surface]x:0>6};
        \\  border: 1px solid #{[border]x:0>6};
        \\  color: #{[text]x:0>6};
        \\  box-shadow: 0 2px 8px alpha(black, 0.25);
        \\}}
        \\dnd .nom-carry {{ margin: 6px 8px 10px; }}
        \\dnd .nom-bar-carry {{ padding: 0; }}
        \\window.nom .nom-pane-buttons button {{ min-width: 24px; min-height: 24px; padding: 0; color: #{[muted]x:0>6}; background: none; border: none; box-shadow: none; }}
        \\window.nom .nom-pane-buttons button:hover,
        \\window.nom .nom-pane-buttons button.nom-held {{ background-color: alpha(#{[text]x:0>6}, 0.10); color: #{[text]x:0>6}; }}
        \\window.nom .nom-pane-divider {{ min-width: 1px; min-height: 16px; margin: 0 3px; background-color: alpha(#{[text]x:0>6}, 0.36); }}
        \\window.nom .nom-pane-buttons button.nom-lit {{ background-color: alpha(#{[focus]x:0>6}, 0.25); color: #{[focus]x:0>6}; }}
        \\window.nom .nom-pane-title {{
        \\  min-height: 32px;
        \\  padding: 0;
        \\  margin: 0;
        \\  border: none;
        \\  border-bottom: none;
        \\  border-radius: 7px 7px 0 0;
        \\  background-color: transparent;
        \\  background-image: none;
        \\  color: #{[text]x:0>6};
        \\  box-shadow: none;
        \\}}
        \\window.nom .nom-pane-title-pill {{ min-height: 24px; margin-left: 6px; padding: 0 8px 0 9px; border-radius: 999px; }}
        \\window.nom .nom-pane-title-pill:hover {{ background-color: alpha(#{[text]x:0>6}, 0.10); }}
        \\window.nom .nom-pane-titlebar {{
        \\  background-color: #{[window]x:0>6};
        \\}}
        \\window.nom .nom-bar.nom-header-over,
        \\window.nom .nom-pane-titlebar.nom-header-over {{ border-bottom: 3px solid alpha(black, 0.055); }}
        \\window.nom .nom-pane-titlebar .nom-pane-header-rule {{
        \\  background-color: alpha(#{[divider]x:0>6}, 0.55);
        \\  min-height: 1px;
        \\}}
        \\window.nom .nom-pane-title:focus-visible {{
        \\  outline: 1px solid #{[focus]x:0>6};
        \\  outline-offset: -2px;
        \\}}
        \\window.nom .nom-sidebar {{
        \\  background-color: #{[sidebar]x:0>6};
        \\}}
        \\window.nom .nom-sidebar-header {{
        \\  padding: 6px;
        \\}}
        \\window.nom .nom-compact .nom-sidebar-header {{ padding: 0 6px 12px; }}
        \\window.nom .nom-pane-toggle {{ margin-left: 6px; min-width: 32px; min-height: 24px; padding: 0; }}
        \\window.nom .nom-pane-carries .nom-pane-title-pill {{ margin-left: 0; padding-left: 6px; }}
        \\window.nom .nom-sidebar-footer button {{
        \\  min-width: 24px;
        \\  padding: 4px 2px;
        \\}}
        \\window.nom .nom-sidebar-footer entry {{
        \\  padding-left: 3px;
        \\  padding-right: 2px;
        \\  min-width: 0;
        \\}}
        \\window.nom list.nom-sidebar-rows > row.nom-drop-above {{
        \\  box-shadow: inset 0 2px 0 #{[accent]x:0>6};
        \\}}
        \\window.nom list.nom-sidebar-rows > row.nom-drop-below {{
        \\  box-shadow: inset 0 -2px 0 #{[accent]x:0>6};
        \\}}
        \\window.nom .nom-dot {{
        \\  min-width: 7px;
        \\  min-height: 7px;
        \\  margin: 2px 1px 0 0;
        \\  border-radius: 50%;
        \\  background-color: #{[attention]x:0>6};
        \\}}
        \\window.nom .nom-eye:checked .nom-dot {{
        \\  opacity: 0;
        \\}}
        \\window.nom list.nom-sidebar-rows {{
        \\  font-size: {[sidebar_px]d}px;
        \\  background: transparent;
        \\  color: #{[soft]x:0>6};
        \\}}
        \\window.nom list.nom-sidebar-rows > row {{
        \\  min-height: 0;
        \\  margin: 1px 0;
        \\  padding: 0 0.57em;
        \\  border-radius: 1.07em;
        \\  background: transparent;
        \\  box-shadow: none;
        \\}}
        \\window.nom .nom-row-body {{ min-height: 2.15em; }}
        \\window.nom .nom-row-item .nom-row-body {{
        \\  min-height: 0;
        \\  padding: 0.4em 0 0.47em;
        \\}}
        \\window.nom .nom-bar {{ min-height: 44px; padding: 0 6px; }}
        \\window.nom .nom-bar-session,
        \\window.nom .nom-bar-tabs {{ font-size: {[sidebar_px]d}px; color: #{[soft]x:0>6}; }}
        \\window.nom .nom-bar-session {{ min-height: 2.5em; padding: 0 9px 0 10px; font-weight: normal; }}
        \\window.nom .nom-bar-session .nom-row-lead {{ margin-right: 0.6em; }}
        \\window.nom .nom-bar-name {{ font-weight: bold; }}
        \\window.nom .nom-bar-tabs {{ padding: 0 2px; }}
        \\window.nom .nom-bar-tab {{ margin: 2px 1px; border-radius: 999px; }}
        \\window.nom .nom-bar-tab > box {{ min-height: 30px; padding: 0 0.87em 0 0.57em; }}
        \\window.nom .nom-bar-tabs:drop(active) {{ box-shadow: none; }}
        \\window.nom .nom-bar-tabs > .nom-drop-above {{ box-shadow: -2px 0 0 0 #{[accent]x:0>6}; }}
        \\window.nom .nom-bar-tabs > .nom-drop-below {{ box-shadow: 2px 0 0 0 #{[accent]x:0>6}; }}
        \\window.nom .nom-bar-tabs .nom-bar-tab.nom-row-stale,
        \\window.nom list.nom-sidebar-rows > row.nom-row-stale {{ color: #{[quiet]x:0>6}; }}
        \\window.nom .nom-bar-tab.nom-row-stale .nom-row-lead image,
        \\window.nom list.nom-sidebar-rows > row.nom-row-stale .nom-row-lead image {{ opacity: 0.5; }}
        \\window.nom .nom-bar-tab:hover,
        \\window.nom list.nom-sidebar-rows > row:hover {{ color: #{[title]x:0>6}; }}
        \\window.nom list.nom-sidebar-rows > row.nom-row-session,
        \\window.nom list.nom-sidebar-rows > row.nom-row-host_group,
        \\window.nom list.nom-sidebar-rows > row.nom-row-group,
        \\window.nom list.nom-sidebar-rows > row.nom-row-note {{
        \\  color: #{[quiet]x:0>6};
        \\}}
        \\window.nom list.nom-sidebar-rows > row.nom-row-session:hover,
        \\window.nom list.nom-sidebar-rows > row.nom-row-host_group:hover {{
        \\  color: #{[title]x:0>6};
        \\}}
        \\window.nom list.nom-sidebar-rows > row.nom-row-group {{ margin: 0; }}
        \\window.nom .nom-row-group .nom-row-body {{ min-height: 2.4em; }}
        \\window.nom list.nom-sidebar-rows > row.nom-row-note,
        \\window.nom list.nom-rows-activity > row.nom-row-session {{ margin: 0; }}
        \\window.nom .nom-row-note .nom-row-body,
        \\window.nom .nom-rows-activity .nom-row-session .nom-row-body {{ min-height: 1.6em; }}
        \\window.nom .nom-row-head > label {{
        \\  font-size: 0.86em;
        \\}}
        \\window.nom .nom-bar-tab.nom-row-shown,
        \\window.nom list.nom-sidebar-rows > row.nom-row-shown {{
        \\  color: #{[title]x:0>6};
        \\}}
        \\window.nom .nom-bar-tab.nom-row-shown,
        \\window.nom list.nom-sidebar-rows > row.nom-row-shown:not(.nom-row-session) {{
        \\  background-color: #{[raised]x:0>6};
        \\  outline: 1px solid #{[raised_line]x:0>6};
        \\  outline-offset: -1px;
        \\}}
        \\window.nom list.nom-sidebar-rows > row.nom-row:focus-visible {{
        \\  outline: 2px solid #{[accent]x:0>6};
        \\  outline-offset: -2px;
        \\}}
        \\window.nom list.nom-sidebar-rows > row:active {{
        \\  background-color: alpha(#{[text]x:0>6}, 0.12);
        \\}}
        \\window.nom .nom-row-lead {{
        \\  min-width: 1.15em;
        \\  min-height: 1.15em;
        \\  margin-right: 0.43em;
        \\}}
        \\window.nom .nom-row-end {{ margin-left: 0.43em; }}
        \\window.nom .nom-row-lead image {{
        \\  -gtk-icon-size: 1.15em;
        \\}}
        \\window.nom .nom-row-lead image.nom-tile {{
        \\  -gtk-icon-size: 0.85em;
        \\  padding: 0.1em 0.19em;
        \\  border: 0.05em solid transparent;
        \\  border-radius: 0.3em;
        \\}}
        \\window.nom image.nom-tile-terminal {{ background-color: #2d2f2e; color: #e6efe6; }}
        \\window.nom image.nom-tile-editor {{ background-color: #3f8a52; color: #ffffff; }}
        \\window.nom image.nom-tile-remote {{ background-color: #3f7ab8; color: #ffffff; }}
        \\window.nom image.nom-tile-build {{ background-color: #a8742f; color: #ffffff; }}
        \\window.nom image.nom-tile-files {{ background-color: #8c7a2a; color: #ffffff; }}
        \\window.nom image.nom-tile-pager {{ background-color: #6a7199; color: #ffffff; }}
        \\window.nom image.nom-tile-agent {{ background-color: #c8683f; color: #ffffff; }}
        \\window.nom image.nom-tile-theme {{ background-color: #{[window]x:0>6}; border-color: #{[text]x:0>6}; color: #{[text]x:0>6}; }}
        \\window.nom image.nom-tile-accent {{ background-color: #{[accent]x:0>6}; border-color: #{[accent]x:0>6}; color: #{[accent_text]x:0>6}; }}
        \\window.nom image.nom-tile-grey {{ background-color: transparent; border-color: alpha(#{[muted]x:0>6}, 0.6); color: #{[muted]x:0>6}; }}
        \\window.nom .nom-row-forward .nom-row-lead image {{ color: #{[quiet]x:0>6}; }}
        \\@keyframes nom-row-hop {{
        \\  0% {{ transform: translateY(0); }}
        \\  12% {{ transform: translateY(-3px); }}
        \\  24% {{ transform: translateY(0); }}
        \\  100% {{ transform: translateY(0); }}
        \\}}
        \\window.nom .nom-row-hops .nom-row-lead image {{
        \\  animation: nom-row-hop {[beat_ms]d}ms ease-in-out infinite;
        \\}}
        \\window.nom .nom-row-behind-1,
        \\window.nom .nom-row-behind-2 {{
        \\  opacity: 0.6;
        \\}}
        \\window.nom .nom-row-behind-1 {{ transform: translateY(-0.2em); }}
        \\window.nom .nom-row-behind-2 {{ transform: translateY(-0.4em); }}
        \\window.nom .nom-row-lead .nom-row-behind-1 image,
        \\window.nom .nom-row-lead .nom-row-behind-2 image {{
        \\  margin-bottom: -0.95em;
        \\}}
        \\window.nom .nom-row-dot {{
        \\  min-width: 0.43em;
        \\  min-height: 0.43em;
        \\  border-radius: 50%;
        \\  box-shadow: 0 0 0 1px #{[sidebar]x:0>6};
        \\}}
        \\window.nom .nom-row-dot-unseen,
        \\window.nom .nom-row-dot-blocked {{
        \\  background-color: #{[attention]x:0>6};
        \\}}
        \\window.nom .nom-row-dot-failed,
        \\window.nom .nom-row-group .nom-row-dot-blocked {{
        \\  background-color: #{[error_color]x:0>6};
        \\}}
        \\window.nom .nom-row-dot-asking {{ background-color: #{[warning]x:0>6}; }}
        \\window.nom .nom-row-group .nom-row-dot {{
        \\  margin-left: 0.4em;
        \\}}
        \\window.nom .nom-row-second {{
        \\  color: #{[quiet]x:0>6};
        \\  font-size: 0.86em;
        \\}}
        \\window.nom .nom-row-shown .nom-row-second {{ color: #{[soft]x:0>6}; }}
        \\window.nom .nom-row-marquee {{ border-spacing: 2.44em; }}
        \\window.nom .nom-sidebar-rows undershoot.left {{ background: linear-gradient(to right, currentColor, alpha(currentColor, 0) 0.81em); }}
        \\window.nom .nom-sidebar-rows undershoot.right {{ background: linear-gradient(to left, currentColor, alpha(currentColor, 0) 0.81em); }}
        \\window.nom .nom-bar undershoot.left {{ background: linear-gradient(to right, var(--shade-color), transparent 8px); }}
        \\window.nom .nom-bar undershoot.right {{ background: linear-gradient(to left, var(--shade-color), transparent 8px); }}
        \\window.nom .nom-row-second undershoot {{ color: #{[sidebar]x:0>6}; }}
        \\window.nom .nom-row-shown .nom-row-second undershoot {{ color: #{[raised]x:0>6}; }}
        \\window.nom .nom-row-tab .nom-row-marquee {{ border-spacing: 2.1em; }}
        \\window.nom .nom-row-tab undershoot.left {{ background: linear-gradient(to right, currentColor, alpha(currentColor, 0) 0.7em); }}
        \\window.nom .nom-row-tab undershoot.right {{ background: linear-gradient(to left, currentColor, alpha(currentColor, 0) 0.7em); }}
        \\window.nom .nom-row-tab undershoot {{ color: #{[sidebar]x:0>6}; }}
        \\window.nom .nom-row-tab.nom-row-shown undershoot {{ color: #{[raised]x:0>6}; }}
        \\window.nom .nom-row-chip undershoot {{ color: #{[pill]x:0>6}; }}
        \\window.nom .nom-row-shown .nom-row-chip undershoot {{ color: #{[raised_pill]x:0>6}; }}
        \\window.nom .nom-row-chip {{
        \\  margin-top: 0.47em;
        \\  padding: 2px 0.75em;
        \\  border-radius: 999px;
        \\  background-color: #{[pill]x:0>6};
        \\  color: #{[soft]x:0>6};
        \\  font-size: 0.86em;
        \\}}
        \\window.nom .nom-row-shown .nom-row-chip {{ background-color: #{[raised_pill]x:0>6}; }}
        \\window.nom .nom-row-chip.nom-row-chip-box {{
        \\  padding: 0.3em 0.75em;
        \\  border-radius: 0.8em;
        \\}}
        \\window.nom .nom-row-chip-kind {{
        \\  color: #{[accent]x:0>6};
        \\}}
        \\window.nom .nom-row-button {{
        \\  min-width: 0;
        \\  min-height: 0;
        \\  padding: 0;
        \\  border: none;
        \\  border-radius: 50%;
        \\}}
        \\window.nom .nom-row-pill {{
        \\  min-height: 0;
        \\  padding: 2px 8px;
        \\  margin: -1px -2px -1px 0;
        \\  border-radius: 999px;
        \\  color: #{[warning]x:0>6};
        \\  background-color: alpha(#{[warning]x:0>6}, 0.15);
        \\  font-size: 0.86em;
        \\  font-weight: 600;
        \\}}
        \\window.nom .nom-row-pill:hover {{ background-color: alpha(#{[warning]x:0>6}, 0.24); }}
        \\window.nom .nom-row-button image,
        \\window.nom image.nom-row-muted {{
        \\  -gtk-icon-size: 1em;
        \\}}
        \\window.nom image.nom-row-muted {{ color: #{[quiet]x:0>6}; }}
        \\window.nom .nom-question {{ margin: 6px 6px 2px 6px; }}
        \\window.nom .nom-question-title {{ font-weight: bold; }}
        \\window.nom .nom-question-line {{ color: #{[muted]x:0>6}; }}
        \\window.nom .nom-question button {{
        \\  font-weight: normal;
        \\  border-radius: 10px;
        \\  padding: 6px 18px;
        \\}}
        \\window.nom .nom-question button.nom-question-show {{
        \\  min-width: 0;
        \\  min-height: 0;
        \\  padding: 1px;
        \\  border-radius: 50%;
        \\  color: #{[panel]x:0>6};
        \\  background-color: #{[muted]x:0>6};
        \\}}
        \\window.nom .nom-question button.nom-close-confirm {{
        \\  color: #{[error_color]x:0>6};
        \\  background-color: alpha(#{[error_color]x:0>6}, 0.16);
        \\}}
        \\window.nom .nom-question button.nom-close-confirm:hover {{
        \\  background-color: alpha(#{[error_color]x:0>6}, 0.24);
        \\}}
        \\window.nom .nom-uploads {{ margin: 5px 8px 4px; font-size: 14px; font-weight: 500; }}
        \\window.nom .nom-upload-icon,
        \\window.nom .nom-upload-words,
        \\window.nom .nom-uploads .nom-card-percent {{ color: #{[muted]x:0>6}; }}
        \\window.nom .nom-upload-words {{ font-size: 0.86em; }}
        \\window.nom .nom-uploads-scroll {{ margin-right: -14px; }}
        \\window.nom .nom-uploads-scroll scrollbar {{ padding: 0; border: none; background: none; }}
        \\window.nom .nom-uploads-scroll scrollbar > range > trough {{ min-width: 4px; margin: 0; border: none; background: none; }}
        \\window.nom .nom-uploads-scroll scrollbar > range > trough > slider {{ min-width: 4px; margin: 0; border: none; border-radius: 999px; background-color: alpha(#{[text]x:0>6}, 0.35); }}
        \\window.nom .nom-uploads-more {{ min-width: 12px; min-height: 1px; margin: 0 -6px; background-color: alpha(#{[text]x:0>6}, 0.15); }}
        \\window.nom .nom-uploads.nom-uploads-scrolls {{ margin-bottom: -2px; }}
        \\window.nom .nom-card {{ margin: 4px 4px 2px 4px; min-width: 14em; }}
        \\window.nom .nom-card-title {{ font-weight: bold; }}
        \\window.nom .nom-card-place,
        \\window.nom .nom-card-dir,
        \\window.nom .nom-card-msg,
        \\window.nom .nom-card-word,
        \\window.nom .nom-card-more,
        \\window.nom .nom-card-percent {{ color: #{[soft]x:0>6}; }}
        \\window.nom .nom-card-dir,
        \\window.nom .nom-card-msg {{ font-size: 0.86em; }}
        \\window.nom .nom-card-lines {{ margin-top: 6px; }}
        \\window.nom .nom-card-lines > * {{ margin-top: 2px; margin-bottom: 2px; }}
        \\window.nom .nom-card-lines > .nom-card-tree {{ margin-top: 0; margin-bottom: 0; }}
        \\window.nom .nom-card-tree {{ min-width: 1px; background-color: #{[raised_line]x:0>6}; }}
        \\window.nom .nom-card-pill {{
        \\  color: #{[soft]x:0>6};
        \\  background-color: #{[raised_pill]x:0>6};
        \\  border-radius: 999px;
        \\  padding: 0 7px;
        \\  font-size: 0.86em;
        \\  font-weight: 600;
        \\}}
        \\window.nom .nom-pie {{ color: #{[online]x:0>6}; }}
        \\window.nom .nom-row-number {{
        \\  color: #{[quiet]x:0>6};
        \\  font-size: 0.86em;
        \\  font-weight: 600;
        \\}}
        \\window.nom .nom-row-shown .nom-row-number {{ color: #{[soft]x:0>6}; }}
        \\window.nom .nom-row-working {{
        \\  border-spacing: 0.15em;
        \\}}
        \\@keyframes nom-row-working-pulse {{
        \\  0% {{ background-color: #{[quiet]x:0>6}; }}
        \\  16.667% {{ background-color: #{[title]x:0>6}; }}
        \\  33.333% {{ background-color: #{[quiet]x:0>6}; }}
        \\  100% {{ background-color: #{[quiet]x:0>6}; }}
        \\}}
        \\window.nom .nom-row-working > box {{
        \\  min-width: 0.22em;
        \\  min-height: 0.22em;
        \\  border-radius: 50%;
        \\  background-color: #{[quiet]x:0>6};
        \\}}
        \\window.nom .nom-rows-working .nom-row-working > box,
        \\window.nom .nom-card .nom-row-working > box {{
        \\  animation: nom-row-working-pulse 1.2s ease-in-out infinite;
        \\}}
        \\window.nom .nom-row-working > box:nth-child(2) {{
        \\  animation-delay: 0.4s;
        \\}}
        \\window.nom .nom-row-working > box:nth-child(3) {{
        \\  animation-delay: 0.8s;
        \\}}
        \\window.nom floating-sheet > sheet,
        \\window.nom bottom-sheet > sheet {{
        \\  background-color: #{[window]x:0>6};
        \\  color: #{[text]x:0>6};
        \\}}
        \\window.nom popover.background {{
        \\  background-color: transparent;
        \\}}
        \\window.nom popover.background > contents {{
        \\  background-color: #{[panel]x:0>6};
        \\  color: #{[text]x:0>6};
        \\  border-color: #{[border]x:0>6};
        \\  box-shadow: 0 1px 3px alpha(black, 0.16), 0 6px 18px alpha(black, 0.22);
        \\}}
        \\window.nom popover.nom-hover.background > contents {{
        \\  background-color: #{[raised]x:0>6};
        \\  color: #{[title]x:0>6};
        \\  outline: 1px solid #{[raised_line]x:0>6};
        \\  outline-offset: -1px;
        \\  border-radius: 12px;
        \\}}
        \\window.nom popover.background > arrow {{
        \\  background-color: #{[panel]x:0>6};
        \\  border-color: #{[border]x:0>6};
        \\}}
        \\window.nom popover.menu accelerator {{ color: #{[muted]x:0>6}; }}
        \\window.nom popover.menu modelbutton > image {{ margin-right: 8px; }}
        \\window.nom popover.menu modelbutton:disabled > image {{ filter: opacity(var(--disabled-opacity)); }}
        \\window.nom popover contents button:active {{
        \\  background-color: alpha(#{[text]x:0>6}, 0.12);
        \\}}
        \\window.nom .card {{
        \\  background-color: #{[panel]x:0>6};
        \\  color: #{[text]x:0>6};
        \\  border-color: #{[border]x:0>6};
        \\}}
        \\window.nom entry,
        \\window.nom spinbutton,
        \\window.nom textview {{
        \\  background-color: #{[surface]x:0>6};
        \\  color: #{[text]x:0>6};
        \\  border-color: #{[border]x:0>6};
        \\}}
        \\window.nom text selection {{
        \\  background-color: #{[selected]x:0>6};
        \\  color: #{[selected_text]x:0>6};
        \\}}
        \\window.nom .nom-palette entry selection {{ background-color: alpha(#{[accent]x:0>6}, 0.30); color: #{[text]x:0>6}; }}
        \\window.nom separator {{
        \\  background-color: #{[divider]x:0>6};
        \\}}
        \\window.nom .dim-label {{
        \\  color: #{[muted]x:0>6};
        \\}}
        \\window.nom .nom-pane-terminal-name {{
        \\  font-weight: 500;
        \\  margin-right: 4px;
        \\}}
        \\window.nom .nom-toast {{
        \\  min-width: 320px;
        \\  padding: 8px 8px 8px 14px;
        \\  border-radius: 999px;
        \\  background-color: #{[panel]x:0>6};
        \\  color: #{[text]x:0>6};
        \\  box-shadow: 0 4px 14px alpha(black, 0.28);
        \\}}
        \\window.nom .nom-toast-title {{ font-weight: 600; }}
        \\window.nom .nom-toast-open {{ border-radius: 22px; padding-bottom: 12px; }}
        \\window.nom .nom-toast-folds .nom-toast-head,
        \\window.nom .nom-toast-open > image {{ min-height: 28px; }}
        \\window.nom .nom-toast-open .nom-toast-body {{ margin-top: -3px; }}
        \\window.nom .nom-toast button.nom-toast-fold {{ min-width: 20px; min-height: 20px; padding: 0; }}
        \\window.nom .nom-toast-open > button.nom-toast-close {{ margin: 2px 0; }}
        \\window.nom .nom-toast-body {{ color: #{[muted]x:0>6}; font-size: 0.9em; }}
        \\window.nom .nom-toast-warning > image, window.nom .nom-toast-warning .nom-toast-title {{ color: #{[warning]x:0>6}; }}
        \\window.nom .nom-toast-error > image, window.nom .nom-toast-error .nom-toast-title {{ color: #{[error_color]x:0>6}; }}
        \\window.nom .nom-toast button.pill,
        \\window.nom .nom-uploads button.pill {{
        \\  padding: 2px 12px;
        \\  min-height: 24px;
        \\  background-color: alpha(#{[text]x:0>6}, 0.12);
        \\  color: #{[text]x:0>6};
        \\}}
        \\window.nom .nom-toast button.nom-toast-close {{
        \\  min-width: 24px;
        \\  min-height: 24px;
        \\  padding: 0;
        \\  background-color: alpha(#{[text]x:0>6}, 0.08);
        \\  color: #{[text]x:0>6};
        \\}}
        \\window.nom .nom-pill {{
        \\  margin: 8px;
        \\  padding: 3px 10px;
        \\  border-radius: 999px;
        \\  background-color: #{[surface]x:0>6};
        \\  border: 1px solid #{[border]x:0>6};
        \\  font-size: 0.85em;
        \\}}
        \\window.nom .nom-pill-name {{ color: #{[accent]x:0>6}; font-weight: 700; }}
        \\window.nom .nom-pill-key {{
        \\  padding: 0 4px;
        \\  border: 1px solid #{[border]x:0>6};
        \\  border-radius: 4px;
        \\  font-family: monospace;
        \\}}
        \\window.nom .nom-pill-plain {{ color: #{[muted]x:0>6}; }}
        \\window.nom .nom-pill-panel {{ border-radius: 12px; padding: 8px 14px; min-width: 200px; }}
        \\window.nom .nom-pill-row {{ color: #{[text]x:0>6}; }}
        \\window.nom button.nom-pill-button {{ min-height: 0; padding: 0 4px; color: #{[text]x:0>6}; }}
        \\window.nom .nom-exited {{
        \\  margin: 6px;
        \\  padding: 3px 10px;
        \\  border-radius: 999px;
        \\  background-color: #{[surface_hover]x:0>6};
        \\  color: #{[muted]x:0>6};
        \\  font-size: 0.85em;
        \\  font-weight: 600;
        \\}}
        \\window.nom .nom-pane-stats {{
        \\  font-family: monospace;
        \\  font-size: 0.75em;
        \\  padding: 4px 6px;
        \\  margin: 4px;
        \\  border-radius: 4px;
        \\  color: #ffffff;
        \\  background-color: alpha(#000000, 0.7);
        \\}}
        \\window.nom .success {{ color: #{[online]x:0>6}; }}
        \\window.nom .warning {{ color: #{[warning]x:0>6}; }}
        \\window.nom .error {{ color: #{[error_color]x:0>6}; }}
        \\window.nom statuspage.nom-host-page image {{
        \\  -gtk-icon-size: 40px;
        \\  color: #{[muted]x:0>6};
        \\  opacity: 1;
        \\}}
        \\window.nom tooltip {{
        \\  background-color: #{[hint_surface]x:0>6};
        \\  color: #{[text]x:0>6};
        \\  border-color: #{[hint_border]x:0>6};
        \\}}
    , .{
        .window = palette.window,
        .text = palette.text,
        .sidebar = palette.sidebar,
        .divider = palette.divider,
        .surface_hover = palette.surface_hover,
        .selected = palette.selected,
        .selected_text = palette.selected_text,
        .accent = palette.accent,
        .accent_text = palette.accent_text,
        .panel = palette.panel,
        .border = palette.border,
        .focus = palette.focus,
        .error_color = palette.error_color,
        .attention = palette.attention,
        .surface = palette.surface,
        .muted = palette.muted,
        .title = palette.title,
        .soft = palette.soft,
        .quiet = palette.quiet,
        .raised = palette.raised,
        .raised_line = palette.raised_line,
        .pill = palette.pill,
        .raised_pill = palette.raised_pill,
        .online = palette.online,
        .warning = palette.warning,
        .hint_surface = palette.hint_surface,
        .hint_border = palette.hint_border,
        .sidebar_px = look.sidebar_px,
        .beat_ms = marquee.beat_ms,
        .highlight = look.highlight.rgb,
        .highlight_on = fraction(look.highlight.percent),
        .highlight_off = fraction(pane_paint.backdrop(look.highlight)),
    });
    defer a.free(rules);
    const settings_rules: []const u8 = if (look.tint) try settingsCss(a, palette) else "";
    defer if (look.tint) a.free(settings_rules);
    return std.fmt.allocPrintSentinel(a,
        \\window.nom .nom-pane {{ background-color: #{[terminal]x:0>6}; }}
        \\window.nom .nom-pane.nom-pane-label {{ background-color: #{[window]x:0>6}; }}
        \\window.nom .nom-pane:not(.nom-floating) {{ background-clip: {[ground_clip]s}; }}
        \\window.nom .nom-pane:not(.nom-pane-focused),
        \\window.nom:backdrop .nom-fade-window .nom-pane {{
        \\  border-color: mix(#{[sidebar]x:0>6}, mix(#{[border]x:0>6}, #{[text]x:0>6}, 0.06), {[inactive_surface]d:.2});
        \\  background-color: mix(#{[sidebar]x:0>6}, #{[terminal]x:0>6}, {[inactive_surface]d:.2});
        \\}}
        \\window.nom .nom-pane.nom-pane-label:not(.nom-pane-focused),
        \\window.nom:backdrop .nom-fade-window .nom-pane.nom-pane-label,
        \\window.nom .nom-pane:not(.nom-pane-focused) .nom-pane-titlebar,
        \\window.nom:backdrop .nom-fade-window .nom-pane-titlebar {{ background-color: mix(#{[sidebar]x:0>6}, #{[window]x:0>6}, {[inactive_surface]d:.2}); }}
        \\window.nom .nom-pane:not(.nom-pane-focused) .nom-pane-header-rule,
        \\window.nom:backdrop .nom-fade-window .nom-pane-header-rule {{ opacity: {[inactive_surface]d:.2}; }}
        \\window.nom .nom-pane:not(.nom-pane-focused) .nom-pane-body,
        \\window.nom .nom-pane:not(.nom-pane-focused) .nom-pane-title > box,
        \\window.nom:backdrop .nom-fade-window .nom-pane-body,
        \\window.nom:backdrop .nom-fade-window .nom-pane-title > box,
        \\window.nom:backdrop .nom-fade-window .nom-pane-focused .nom-pane-titlebar:not(:hover) .nom-pane-buttons {{ opacity: {[inactive_content]d:.2}; }}
        \\{[rules]s}
        \\{[settings_rules]s}
        \\window.nom popover contents button {{ transition: background-color {[motion_ms]d}ms ease-out, box-shadow {[motion_ms]d}ms ease-out; }}
        \\window.nom .nom-pane {{ transition: border-color {[motion_ms]d}ms {[ease_out]s}, background-color {[motion_ms]d}ms {[ease_out]s}; }}
        \\window.nom .nom-pane-titlebar {{ transition: background-color {[motion_ms]d}ms {[ease_out]s}; }}
        \\window.nom .nom-pane-header-rule,
        \\window.nom .nom-pane-body,
        \\window.nom .nom-pane-title > box {{ transition: opacity {[motion_ms]d}ms {[ease_out]s}; }}
        \\window.nom .nom-pane-buttons,
        \\window.nom .nom-pane-handle {{ transition: opacity {[motion_ms]d}ms ease-out; }}
        \\@keyframes nom-appear {{ from {{ opacity: 0; }} to {{ opacity: 1; }} }}
        \\@keyframes nom-reappear {{ from {{ opacity: 0; }} to {{ opacity: 1; }} }}
        \\window.nom box.nom-appear,
        \\window.nom popover.nom-appear > contents {{ animation: {[appear]s} {[motion_ms]d}ms {[ease_out]s}; }}
        \\window.nom box.nom-reappear,
        \\window.nom popover.nom-reappear > contents {{ animation: {[reappear]s} {[motion_ms]d}ms {[ease_out]s}; }}
    , .{
        .sidebar = palette.sidebar,
        .border = palette.border,
        .text = palette.text,
        .window = palette.window,
        .terminal = look.terminal,
        .ground_clip = @as([]const u8, if (look.terminal == palette.window) "border-box" else "padding-box"),
        .inactive_content = fraction(look.inactive_content),
        .inactive_surface = fraction(look.inactive_surface),
        .rules = rules,
        .settings_rules = settings_rules,
        .motion_ms = look.motion_ms,
        .ease_out = ease_out,
        .appear = @as([]const u8, if (look.motion_ms > 0) "nom-appear" else "none"),
        .reappear = @as([]const u8, if (look.motion_ms > 0) "nom-reappear" else "none"),
    }, 0);
}

/// The Settings window in the theme's colours, through libadwaita's own
/// where it has one. With Tint with theme off none of it is written, and the
/// window is libadwaita's.
fn settingsCss(a: std.mem.Allocator, palette: theme.ChromePalette) ![]u8 {
    return std.fmt.allocPrint(a,
        \\window.nom-settings {{
        \\  --window-bg-color: #{[window]x:0>6};
        \\  --window-fg-color: #{[text]x:0>6};
        \\  --sidebar-bg-color: #{[sidebar]x:0>6};
        \\  --sidebar-backdrop-color: #{[sidebar]x:0>6};
        \\  --sidebar-fg-color: #{[title]x:0>6};
        \\  --sidebar-border-color: #{[border]x:0>6};
        \\  --sidebar-shade-color: #{[border]x:0>6};
        \\  --view-bg-color: #{[panel]x:0>6};
        \\  --view-fg-color: #{[text]x:0>6};
        \\  --card-bg-color: #{[panel]x:0>6};
        \\  --card-fg-color: #{[text]x:0>6};
        \\  --card-shade-color: #{[raised]x:0>6};
        \\  --dialog-bg-color: #{[window]x:0>6};
        \\  --dialog-fg-color: #{[text]x:0>6};
        \\  --popover-bg-color: #{[panel]x:0>6};
        \\  --popover-fg-color: #{[text]x:0>6};
        \\  --popover-shade-color: #{[border]x:0>6};
        \\  --accent-bg-color: #{[accent]x:0>6};
        \\  --accent-fg-color: #{[accent_text]x:0>6};
        \\  --accent-color: #{[accent]x:0>6};
        \\  --success-color: #{[online]x:0>6};
        \\  --warning-color: #{[warning]x:0>6};
        \\  --error-color: #{[error_color]x:0>6};
        \\}}
        \\window.nom-settings.csd {{ outline-color: #{[border]x:0>6}; }}
        \\window.nom-settings list.boxed-list, window.nom-settings .card {{ box-shadow: 0 0 0 1px #{[border]x:0>6}; }}
        \\window.nom-settings .navigation-sidebar > row {{ color: #{[soft]x:0>6}; }}
        \\window.nom-settings .navigation-sidebar > row:selected {{
        \\  background-color: #{[raised]x:0>6};
        \\  color: #{[title]x:0>6};
        \\  box-shadow: inset 0 0 0 1px #{[raised_line]x:0>6};
        \\}}
        \\window.nom-settings entry.search {{ background-color: #{[pill]x:0>6}; }}
        \\window.nom-settings .dim-label,
        \\window.nom-settings .dimmed,
        \\window.nom-settings row label.subtitle,
        \\window.nom-settings entry.search > image,
        \\window.nom-settings entry placeholder {{ color: #{[muted]x:0>6}; opacity: 1; }}
        \\window.nom-settings row.entry.error .dimmed {{ color: var(--error-color); }}
        \\window.nom-settings {[plain]s},
        \\window.nom-settings windowcontrols > button > image {{ background-color: #{[raised]x:0>6}; color: #{[title]x:0>6}; }}
        \\window.nom-settings {[plain]s}:hover,
        \\window.nom-settings {[plain]s}:active,
        \\window.nom-settings windowcontrols > button:hover > image {{ background-color: #{[raised_pill]x:0>6}; }}
        \\window.nom-settings windowcontrols > {[plain]s},
        \\window.nom-settings menubutton.flat > {[plain]s} {{ background-color: transparent; }}
        \\window.nom-settings menubutton.flat > {[plain]s}:hover {{ background-color: #{[raised]x:0>6}; }}
        \\window.nom-settings switch:checked > slider {{ background-color: #{[accent_text]x:0>6}; }}
    , .{
        .plain = "button:not(.flat):not(.suggested-action):not(.destructive-action)",
        .window = palette.window,
        .text = palette.text,
        .title = palette.title,
        .soft = palette.soft,
        .muted = palette.muted,
        .sidebar = palette.sidebar,
        .border = palette.border,
        .panel = palette.panel,
        .pill = palette.pill,
        .raised = palette.raised,
        .raised_line = palette.raised_line,
        .raised_pill = palette.raised_pill,
        .accent = palette.accent,
        .accent_text = palette.accent_text,
        .online = palette.online,
        .warning = palette.warning,
        .error_color = palette.error_color,
    });
}
