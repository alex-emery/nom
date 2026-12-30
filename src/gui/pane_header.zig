//! A pane's header: Toggle Sidebar on the pane that carries it, its title and icon, its buttons, a press that focuses the pane, its menu, and the program's tint; a button whose icon carries a dot, as Toggle Sidebar's does, and a button's tooltip with its action's chord, which the sidebar's buttons share.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const theme = @import("../desk/theme.zig");
const actions = @import("../desk/actions.zig");
const api = @import("../rex/api.zig");
const popover = @import("popover.zig");

pub const Event = union(enum) {
    focus,
    menu: popover.Anchor,
    /// A button pressed on the focused pane.
    act: actions.Action,
    sidebar,
};

pub const DottedButton = struct {
    button: *c.GtkWidget,
    dot: *c.GtkWidget,

    pub fn init(icon_name: [*:0]const u8, words: [*:0]const u8) DottedButton {
        const icon = dotted(icon_name);
        const b = c.gtk_button_new().?;
        c.gtk_button_set_child(@ptrCast(b), icon.overlay);
        c.gtk_widget_set_focus_on_click(b, 0);
        c.gtk_widget_add_css_class(b, "flat");
        c.gtk_widget_set_tooltip_text(b, words);
        c.gtk_accessible_update_property(@ptrCast(b), c.GTK_ACCESSIBLE_PROPERTY_LABEL, words, @as(c_int, -1));
        return .{ .button = b, .dot = icon.dot };
    }
};

pub fn dotted(icon: [*:0]const u8) struct { overlay: *c.GtkWidget, dot: *c.GtkWidget } {
    const overlay = c.gtk_overlay_new().?;
    c.gtk_overlay_set_child(@ptrCast(overlay), c.gtk_image_new_from_icon_name(icon).?);
    const dot = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
    c.gtk_widget_add_css_class(dot, "nom-dot");
    c.gtk_widget_set_halign(dot, c.GTK_ALIGN_END);
    c.gtk_widget_set_valign(dot, c.GTK_ALIGN_START);
    c.gtk_widget_set_can_target(dot, 0);
    c.gtk_widget_set_visible(dot, 0);
    c.gtk_overlay_add_overlay(@ptrCast(overlay), dot);
    return .{ .overlay = overlay, .dot = dot };
}

pub const Calls = struct {
    ctx: *anyopaque,
    event: *const fn (*anyopaque, api.BlockId, Event) void,
    chord: *const fn (*anyopaque, actions.Action, []u8) []const u8,
};

pub const Header = struct {
    root: *c.GtkWidget,
    button: *c.GtkWidget,
    handle: *c.GtkWidget,
    lead: *c.GtkWidget,
    icon: *c.GtkWidget,
    label: *c.GtkWidget,
    toggle: DottedButton,
    calls: Calls,
    block: api.BlockId,
    /// The buttons at the header's right, which the style shows while the
    /// pointer is over the header; those past the pane's are hidden.
    buttons: [actions.max_buttons]*c.GtkWidget = undefined,
    shown: [actions.max_buttons]?actions.Button = @splat(null),
    /// A press on a button of an unfocused pane only focuses it.
    focused: bool = false,
    tint: ?u24 = null,
    /// The tint's rules, on the display, for this header's name alone.
    tint_css: ?*c.GtkCssProvider = null,
    name: [24]u8 = undefined,

    /// The handle is there on a tiled pane, which a float's header drag moves instead.
    pub fn setMovable(self: *Header, on: bool) void {
        c.gtk_widget_set_visible(self.handle, @intFromBool(on));
        g.setClass(self.lead, "nom-movable", on);
    }

    pub fn init(self: *Header, calls: Calls, block: api.BlockId) void {
        const root = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_add_css_class(root, "nom-pane-titlebar");
        // The buttons lie over the title's end, so they take none of its
        // width while hidden.
        const bar = c.gtk_overlay_new().?;
        const button = c.gtk_button_new().?;
        c.gtk_widget_set_focus_on_click(button, 0);
        c.gtk_widget_set_hexpand(button, 1);
        c.gtk_widget_add_css_class(button, "nom-pane-title");
        const row = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        const icon = c.gtk_image_new().?;
        const label = c.gtk_label_new("").?;
        c.gtk_label_set_ellipsize(@ptrCast(label), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_xalign(@ptrCast(label), 0);
        c.gtk_widget_set_hexpand(label, 1);
        c.gtk_widget_add_css_class(label, "nom-pane-terminal-name");
        const handle = c.gtk_label_new("\u{2725}").?;
        c.gtk_widget_add_css_class(handle, "nom-pane-handle");
        c.gtk_widget_set_tooltip_text(handle, "Drag to move this pane, or Alt+drag anywhere in it");
        c.gtk_widget_set_cursor_from_name(handle, "grab");
        c.gtk_widget_set_visible(handle, 0);
        const lead = c.gtk_overlay_new().?;
        c.gtk_overlay_set_child(@ptrCast(lead), icon);
        c.gtk_overlay_add_overlay(@ptrCast(lead), handle);
        c.gtk_box_append(@ptrCast(row), lead);
        c.gtk_box_append(@ptrCast(row), label);
        c.gtk_button_set_child(@ptrCast(button), row);
        const box = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 2).?;
        c.gtk_widget_add_css_class(box, "nom-pane-buttons");
        c.gtk_widget_set_halign(box, c.GTK_ALIGN_END);
        const toggle = DottedButton.init("sidebar-show-symbolic", "Toggle Sidebar");
        c.gtk_widget_add_css_class(toggle.button, "nom-pane-toggle");
        c.gtk_widget_set_valign(toggle.button, c.GTK_ALIGN_CENTER);
        c.gtk_widget_set_visible(toggle.button, 0);
        const line = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_box_append(@ptrCast(line), toggle.button);
        c.gtk_box_append(@ptrCast(line), button);
        c.gtk_overlay_set_child(@ptrCast(bar), line);
        c.gtk_overlay_add_overlay(@ptrCast(bar), box);
        const rule = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_add_css_class(rule, "nom-pane-header-rule");
        c.gtk_box_append(@ptrCast(root), bar);
        c.gtk_box_append(@ptrCast(root), rule);
        self.* = .{ .root = root, .button = button, .handle = handle, .lead = lead, .icon = icon, .label = label, .toggle = toggle, .calls = calls, .block = block };
        c.gtk_widget_set_name(root, (std.fmt.bufPrintSentinel(&self.name, "nom-h{x}", .{@intFromPtr(self)}, 0) catch unreachable).ptr);
        for (&self.buttons) |*b| {
            b.* = c.gtk_button_new().?;
            c.gtk_widget_set_focus_on_click(b.*, 0);
            c.gtk_widget_set_visible(b.*, 0);
            c.gtk_widget_set_has_tooltip(b.*, 1);
            g.connect(b.*, "clicked", &pressed, self);
            g.connect(b.*, "query-tooltip", &tooltip, self);
            c.gtk_box_append(@ptrCast(box), b.*);
        }
        g.connect(button, "clicked", &clicked, self);
        g.connect(toggle.button, "clicked", &toggled, self);
        const secondary = c.gtk_gesture_click_new().?;
        c.gtk_gesture_single_set_button(@ptrCast(secondary), c.GDK_BUTTON_SECONDARY);
        g.connect(secondary, "pressed", &menuPressed, self);
        c.gtk_widget_add_controller(bar, @ptrCast(secondary));
    }

    pub fn deinit(self: *Header, display: *c.GdkDisplay) void {
        const css = self.tint_css orelse return;
        c.gtk_style_context_remove_provider_for_display(display, @ptrCast(css));
        g.unref(css);
    }

    fn menuPressed(press: *c.GtkGestureClick, _: c.gint, x: f64, y: f64, data: ?*anyopaque) callconv(.c) void {
        const self: *Header = @ptrCast(@alignCast(data));
        self.calls.event(self.calls.ctx, self.block, .{ .menu = .pressed(press, x, y) });
    }

    pub fn set(self: *Header, text: []const u8, icon: [:0]const u8) void {
        g.setText(self.label, text);
        g.setIcon(self.icon, icon);
    }

    pub fn setButtons(self: *Header, items: []const actions.Button) void {
        for (self.buttons, &self.shown, 0..) |w, *held, i| {
            const want: ?actions.Button = if (i < items.len) items[i] else null;
            if (std.meta.eql(want, held.*)) continue;
            held.* = want;
            c.gtk_widget_set_visible(w, @intFromBool(want != null));
            const b = want orelse continue;
            c.gtk_button_set_icon_name(@ptrCast(w), b.icon.ptr);
            g.setClass(w, "nom-lit", b.lit);
        }
    }

    /// The program's colour behind the header while the padding fills, with
    /// black or white text, whichever reads on it; null for the theme's.
    pub fn setTint(self: *Header, tint: ?u24) void {
        if (tint == self.tint) return;
        self.tint = tint;
        const css = self.tint_css orelse made: {
            const p = c.gtk_css_provider_new().?;
            c.gtk_style_context_add_provider_for_display(c.gtk_widget_get_display(self.root), @ptrCast(p), c.GTK_STYLE_PROVIDER_PRIORITY_USER);
            self.tint_css = p;
            break :made p;
        };
        var buf: [192]u8 = undefined;
        const name = std.mem.sliceTo(&self.name, 0);
        const text = if (tint) |bg| std.fmt.bufPrintSentinel(&buf, "#{s} {{ background-image: image(#{x:0>6}); background-origin: border-box; }} #{s} image, #{s} label {{ color: #{x:0>6}; }}", .{ name, bg, name, name, @as(u24, if (theme.luma(bg) > 150) 0 else 0xffffff) }, 0) catch unreachable else "";
        c.gtk_css_provider_load_from_string(css, text.ptr);
    }

    fn clicked(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Header = @ptrCast(@alignCast(data));
        self.calls.event(self.calls.ctx, self.block, .focus);
    }

    fn toggled(_: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Header = @ptrCast(@alignCast(data));
        self.calls.event(self.calls.ctx, self.block, .sidebar);
    }

    pub fn setToggle(self: *Header, on: bool, dot: bool) void {
        g.setVisible(self.toggle.button, on);
        g.setVisible(self.toggle.dot, dot);
        g.setClass(self.root, "nom-pane-carries", on);
    }

    fn buttonOf(self: *Header, w: *anyopaque) ?actions.Button {
        for (self.buttons, self.shown) |held, b| if (@as(*anyopaque, held) == w) return b;
        return null;
    }

    fn pressed(w: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Header = @ptrCast(@alignCast(data));
        const b = self.buttonOf(w) orelse return;
        self.calls.event(self.calls.ctx, self.block, if (self.focused) .{ .act = b.action } else .focus);
    }

    fn tooltip(w: *c.GtkWidget, _: c.gint, _: c.gint, _: c.gboolean, tip: *c.GtkTooltip, data: ?*anyopaque) callconv(.c) c.gboolean {
        const self: *Header = @ptrCast(@alignCast(data));
        const b = self.buttonOf(w) orelse return 0;
        return actionTooltip(tip, b.label, b.action, self.calls.ctx, self.calls.chord);
    }
};

pub fn actionTooltip(tip: *c.GtkTooltip, words: []const u8, action: actions.Action, ctx: *anyopaque, chord: *const fn (*anyopaque, actions.Action, []u8) []const u8) c.gboolean {
    var keys_buf: [48]u8 = undefined;
    var buf: [96]u8 = undefined;
    const keys = chord(ctx, action, &keys_buf);
    c.gtk_tooltip_set_text(tip, (std.fmt.bufPrintSentinel(&buf, "{s}{s}{s}", .{ words, if (keys.len > 0) "  " else "", keys }, 0) catch return 0).ptr);
    return 1;
}
