//! Popovers on the window's outer overlay: a menu, a question that asks the person, and the hover card, asked whether they take the keys.
//! Building block: Popovers.
//! Its first question is the close question (gui/window.zig closeAsking).
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const actions = @import("../desk/actions.zig");
const keymap = @import("../desk/keymap.zig");
const style = @import("style.zig");

pub const Anchor = struct {
    widget: *c.GtkWidget,
    side: c.GtkPositionType = c.GTK_POS_BOTTOM,
    arrow: bool = true,
    /// A point in the widget; null points at all of it.
    point: ?[2]f64 = null,
    /// Points at the square at the widget's right end, where a sidebar
    /// row's end sits, as Rex.app's question points at the row's x.
    trail: bool = false,
    from_start: bool = false,

    /// Puts a menu's top left corner at the press that opened it.
    pub fn pressed(press: *c.GtkGestureClick, x: f64, y: f64) Anchor {
        return .{ .widget = c.gtk_event_controller_get_widget(@ptrCast(press)).?, .arrow = false, .point = .{ x, y }, .from_start = true };
    }
};

/// The menu item picked, by its index in the items the menu opened with,
/// and, from a submenu, the choice's index.
pub const Pick = struct { item: usize, choice: ?usize = null };
pub const Picked = struct { ctx: *anyopaque, func: *const fn (*anyopaque, Pick) void };
pub const Closed = struct { ctx: *anyopaque, func: *const fn (*anyopaque, ?*c.GtkWidget) void };

pub const Question = struct {
    title: [:0]const u8,
    icon: [:0]const u8,
    line: [:0]const u8,
    button: [:0]const u8,
    /// The → button, which shows what the line names.
    show: bool,
};

/// A confirmation alert's words: the cancel response is the default and
/// the close response, and the confirm one is styled destructive.
pub const Confirm = struct {
    title: [:0]const u8,
    body: ?[:0]const u8 = null,
    cancel: [:0]const u8 = "Cancel",
    confirm: [:0]const u8,
    cancel_id: [:0]const u8 = "cancel",
    confirm_id: [:0]const u8 = "confirm",
};

pub const Flat = struct {
    label: [:0]const u8,
    ctx: *anyopaque,
    handler: *const fn (*c.GtkButton, ?*anyopaque) callconv(.c) void,
};

/// A popover menu of flat buttons, each closing the popover before its
/// handler runs.
pub fn flatMenu(items: []const Flat) *c.GtkWidget {
    const pop = c.gtk_popover_new().?;
    const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
    for (items) |item| {
        const button = c.gtk_button_new_with_label(item.label.ptr).?;
        c.gtk_widget_add_css_class(button, "flat");
        _ = c.g_signal_connect_data(@ptrCast(button), "clicked", @ptrCast(&c.gtk_popover_popdown), pop, null, c.G_CONNECT_SWAPPED);
        g.connect(button, "clicked", item.handler, item.ctx);
        c.gtk_box_append(@ptrCast(box), button);
    }
    c.gtk_popover_set_child(@ptrCast(pop), box);
    return pop;
}

pub fn flatMenuButton(icon: [:0]const u8, items: []const Flat) *c.GtkWidget {
    const menu = c.gtk_menu_button_new().?;
    c.gtk_menu_button_set_icon_name(@ptrCast(menu), icon.ptr);
    c.gtk_widget_add_css_class(menu, "flat");
    c.gtk_menu_button_set_popover(@ptrCast(menu), flatMenu(items));
    return menu;
}

pub fn confirmDialog(over: *c.GtkWidget, words: Confirm, handler: anytype, ctx: ?*anyopaque) void {
    const dialog = c.adw_alert_dialog_new(words.title.ptr, if (words.body) |body| body.ptr else null).?;
    c.adw_alert_dialog_add_response(@ptrCast(dialog), words.cancel_id.ptr, words.cancel.ptr);
    c.adw_alert_dialog_add_response(@ptrCast(dialog), words.confirm_id.ptr, words.confirm.ptr);
    c.adw_alert_dialog_set_response_appearance(@ptrCast(dialog), words.confirm_id.ptr, c.ADW_RESPONSE_DESTRUCTIVE);
    c.adw_alert_dialog_set_default_response(@ptrCast(dialog), words.cancel_id.ptr);
    c.adw_alert_dialog_set_close_response(@ptrCast(dialog), words.cancel_id.ptr);
    g.connect(dialog, "response", handler, ctx);
    c.adw_dialog_present(@ptrCast(dialog), over);
}

/// One menu item's action, and where its index is kept for the callback; a
/// check item has a second, with a boolean state the menu draws as its tick.
const Item = struct { popovers: *Popovers, index: usize, action: *c.GSimpleAction, check: *c.GSimpleAction };

pub const Answer = enum { show, close };
pub const Answered = struct { ctx: *anyopaque, func: *const fn (*anyopaque, Answer) void };

const answer_data = "nom-answer";

pub const Popovers = struct {
    parent: *c.GtkWidget,
    /// A GtkPopoverMenu drawn from a GMenu of desk's items: one action per
    /// item, so a disabled item's action is disabled, and one for a
    /// submenu's choices.
    menu: *c.GtkWidget,
    group: *c.GSimpleActionGroup,
    items: [actions.max_menu]Item = undefined,
    choices: *c.GSimpleAction,
    submenu_item: usize = 0,
    /// The question, and any other content that asks the person something.
    ask: *c.GtkWidget,
    /// The hover card: it takes neither the pointer nor the keys.
    card: *c.GtkWidget,
    picked: ?Picked = null,
    answered: ?Answered = null,
    /// The window's focus when the menu or a question opened, weakly held:
    /// `returned` hears it when the popover closes with the keys.
    return_to: ?*c.GtkWidget = null,
    opened_from: ?*c.GtkWidget = null,
    returned: Closed,

    pub fn init(self: *Popovers, parent: *c.GtkWidget, returned: Closed) void {
        self.* = .{
            .parent = parent,
            .returned = returned,
            // Nested: a submenu opens beside its item, as Rex.app's Move to
            // Session › does.
            .menu = c.gtk_popover_menu_new_from_model_full(null, c.GTK_POPOVER_MENU_NESTED).?,
            .group = c.g_simple_action_group_new().?,
            .choices = c.g_simple_action_new("move-to", @ptrCast("i")).?,
            .ask = c.gtk_popover_new().?,
            .card = c.gtk_popover_new().?,
        };
        for (&self.items, 0..) |*item, i| {
            var name: [16]u8 = undefined;
            item.* = .{ .popovers = self, .index = i, .action = c.g_simple_action_new((std.fmt.bufPrintSentinel(&name, "item-{d}", .{i}, 0) catch unreachable).ptr, null).?, .check = c.g_simple_action_new_stateful((std.fmt.bufPrintSentinel(&name, "check-{d}", .{i}, 0) catch unreachable).ptr, null, c.g_variant_new_boolean(0)).? };
            for ([_]*c.GSimpleAction{ item.action, item.check }) |action| {
                g.connect(action, "activate", &itemPicked, item);
                c.g_action_map_add_action(@ptrCast(self.group), @ptrCast(action));
            }
        }
        g.connect(self.choices, "activate", &choicePicked, self);
        c.g_action_map_add_action(@ptrCast(self.group), @ptrCast(self.choices));
        c.gtk_widget_insert_action_group(self.menu, "row", @ptrCast(self.group));
        c.gtk_popover_set_autohide(@ptrCast(self.card), 0);
        c.gtk_widget_add_css_class(self.card, "nom-hover");
        c.gtk_widget_set_can_target(self.card, 0);
        c.gtk_widget_set_can_focus(self.card, 0);
        for ([_]*c.GtkWidget{ self.menu, self.ask, self.card }) |p| c.gtk_widget_set_parent(p, parent);
        g.connect(self.menu, "closed", &closed, self);
        g.connect(self.ask, "closed", &closed, self);
    }

    /// The menu or a question closed. A popover isn't a root of its own:
    /// the button that had the keys inside it is still the window's focus,
    /// hidden, and no key would reach the window. `returned` says where the
    /// keys go.
    fn closed(popover: *c.GtkPopover, data: ?*anyopaque) callconv(.c) void {
        const self: *Popovers = @ptrCast(@alignCast(data));
        const back = self.return_to;
        self.keep(null);
        const focus = c.gtk_root_get_focus(c.gtk_widget_get_root(self.parent));
        if (focus == null or c.gtk_widget_is_ancestor(focus, @ptrCast(popover)) != 0) self.returned.func(self.returned.ctx, back);
    }

    fn keep(self: *Popovers, widget: ?*c.GtkWidget) void {
        if (self.return_to) |held| c.g_object_remove_weak_pointer(@ptrCast(held), @ptrCast(&self.return_to));
        self.return_to = widget;
        if (widget) |w| c.g_object_add_weak_pointer(@ptrCast(w), @ptrCast(&self.return_to));
    }

    pub fn unparent(self: *Popovers) void {
        self.keep(null);
        for ([_]*c.GtkWidget{ self.menu, self.ask, self.card }) |p| c.gtk_widget_unparent(p);
        for (self.items) |item| {
            g.unref(item.action);
            g.unref(item.check);
        }
        g.unref(self.choices);
        g.unref(self.group);
    }

    /// True while the menu or a question is open: a GTK fact, asked, never kept.
    pub fn takesKeys(self: *const Popovers) bool {
        return c.gtk_widget_get_visible(self.menu) != 0 or c.gtk_widget_get_visible(self.ask) != 0;
    }

    pub fn holds(self: *const Popovers, widget: *c.GtkWidget) bool {
        return self.takesKeys() and self.opened_from == widget;
    }

    pub fn asked(self: *const Popovers) ?*c.GtkWidget {
        return if (c.gtk_widget_get_visible(self.ask) != 0) c.gtk_popover_get_child(@ptrCast(self.ask)) else null;
    }

    pub fn close(self: *Popovers, which: enum { menu, ask, card, all }) void {
        if (which == .menu or which == .all) c.gtk_popover_popdown(@ptrCast(self.menu));
        if (which == .ask or which == .all) c.gtk_popover_popdown(@ptrCast(self.ask));
        if (which == .card or which == .all) c.gtk_popover_popdown(@ptrCast(self.card));
    }

    /// A menu of desk's items, as a GMenu: a section per item section,
    /// each item's chord from the keymap in use at its right, a disabled
    /// item greyed, and a submenu for its choices. `picked` hears the one
    /// chosen. A ticked item is a check.
    pub fn openMenu(self: *Popovers, at: Anchor, items: []const actions.MenuItem, km: *const keymap.Keymap, picked: Picked) void {
        self.picked = picked;
        const model = c.g_menu_new().?;
        defer g.unref(model);
        var section: ?*c.GMenu = null;
        for (items[0..@min(items.len, actions.max_menu)], 0..) |item, i| {
            if (i == 0 or item.section != items[i - 1].section) {
                if (section) |held| appendSection(model, held);
                section = c.g_menu_new().?;
            }
            var text_buf: [96]u8 = undefined;
            var label_buf: [200]u8 = undefined;
            const label = escaped(&label_buf, item.text(&text_buf));
            if (item.choices.len > 0) self.submenu_item = i;
            const entry = if (item.choices.len > 0) submenu(item, label) else entry: {
                var name: [24]u8 = undefined;
                const e = c.g_menu_item_new(label.ptr, (std.fmt.bufPrintSentinel(&name, "row.{s}-{d}", .{ if (item.ticked != null) "check" else "item", i }, 0) catch unreachable).ptr).?;
                if (item.ticked) |on| c.g_simple_action_set_state(self.items[i].check, c.g_variant_new_boolean(@intFromBool(on)));
                break :entry e;
            };
            defer g.unref(entry);
            const themed = c.g_themed_icon_new(item.icon.ptr).?;
            defer g.unref(themed);
            c.g_menu_item_set_icon(entry, @ptrCast(themed));
            c.g_simple_action_set_enabled(self.items[i].action, @intFromBool(item.enabled));
            c.g_simple_action_set_enabled(self.items[i].check, @intFromBool(item.enabled));
            c.g_menu_append_item(section.?, entry);
        }
        if (section) |held| appendSection(model, held);
        c.gtk_popover_menu_set_menu_model(@ptrCast(self.menu), @ptrCast(@alignCast(model)));
        var next: usize = 0;
        finishItems(self.menu, items, km, &next);
        self.close(.card);
        self.popup(self.menu, at);
    }

    /// GTK hides an item's icon beside its words and spells a chord its own
    /// way. Every item of the menu has an icon, and a submenu's have none.
    fn finishItems(root: *c.GtkWidget, items: []const actions.MenuItem, km: *const keymap.Keymap, next: *usize) void {
        var child = c.gtk_widget_get_first_child(root);
        while (child) |w| : (child = c.gtk_widget_get_next_sibling(w)) finishItems(w, items, km, next);
        if (c.g_type_check_instance_is_a(@ptrCast(root), c.gtk_image_get_type()) == 0 or c.gtk_image_get_gicon(@ptrCast(root)) == null) return;
        c.gtk_widget_set_visible(root, 1);
        const words = c.gtk_widget_get_next_sibling(root).?;
        c.gtk_widget_set_hexpand(words, 1);
        var buf: [64]u8 = undefined;
        const chord = switch (items[next.*].do) {
            .action => |a| km.chordOf(actions.spec(a).name, &buf),
            else => "",
        };
        next.* += 1;
        if (chord.len > 0) showChord(c.gtk_widget_get_parent(root).?, words, chord);
    }

    fn showChord(button: *c.GtkWidget, words: *c.GtkWidget, chord: []const u8) void {
        const shown: *c.GtkWidget = @ptrCast(@alignCast(c.g_object_new(c.gtk_label_get_type(), "css-name", "accelerator", @as(?*anyopaque, null)).?));
        g.setText(shown, chord);
        c.gtk_widget_insert_after(shown, button, words);
        _ = c.g_signal_connect_data(@ptrCast(button), "destroy", @ptrCast(&c.gtk_widget_unparent), shown, null, c.G_CONNECT_SWAPPED);
    }

    fn appendSection(model: *c.GMenu, section: *c.GMenu) void {
        c.g_menu_append_section(model, null, @ptrCast(@alignCast(section)));
        g.unref(section);
    }

    fn submenu(item: actions.MenuItem, label: [:0]const u8) *c.GMenuItem {
        const sub = c.g_menu_new().?;
        defer g.unref(sub);
        for (item.choices, 0..) |choice, j| {
            var buf: [200]u8 = undefined;
            var name: [32]u8 = undefined;
            const e = c.g_menu_item_new(escaped(&buf, choice.label).ptr, (std.fmt.bufPrintSentinel(&name, "row.move-to({d})", .{j}, 0) catch unreachable).ptr).?;
            c.g_menu_append_item(sub, e);
            g.unref(e);
        }
        return c.g_menu_item_new_submenu(label.ptr, @ptrCast(@alignCast(sub))).?;
    }

    /// A menu label takes an underscore as a mnemonic's mark: a name's own
    /// underscores are doubled so they show.
    fn escaped(buf: []u8, text: []const u8) [:0]const u8 {
        var n: usize = 0;
        for (text) |ch| {
            const width: usize = if (ch == '_') 2 else 1;
            if (n + width >= buf.len) {
                // Cut where a character starts.
                while (n > 0 and buf[n - 1] & 0xc0 == 0x80) n -= 1;
                if (n > 0 and buf[n - 1] >= 0xc0) n -= 1;
                break;
            }
            @memset(buf[n .. n + width], ch);
            n += width;
        }
        buf[n] = 0;
        return buf[0..n :0];
    }

    fn itemPicked(_: *c.GSimpleAction, _: ?*c.GVariant, data: ?*anyopaque) callconv(.c) void {
        const item: *Item = @ptrCast(@alignCast(data));
        const p = item.popovers.picked orelse return;
        p.func(p.ctx, .{ .item = item.index });
    }

    fn choicePicked(_: *c.GSimpleAction, param: ?*c.GVariant, data: ?*anyopaque) callconv(.c) void {
        const self: *Popovers = @ptrCast(@alignCast(data));
        const p = self.picked orelse return;
        const j = c.g_variant_get_int32(param orelse return);
        if (j < 0) return;
        p.func(p.ctx, .{ .item = self.submenu_item, .choice = @intCast(j) });
    }

    /// Content that asks the person something; it takes the keys, and a
    /// click outside or Escape closes it.
    pub fn openAsk(self: *Popovers, at: Anchor, child: *c.GtkWidget) void {
        self.close(.card);
        c.gtk_popover_set_child(@ptrCast(self.ask), child);
        self.popup(self.ask, at);
    }

    /// The close question, as Rex.app draws it: the title, the program's
    /// icon and line with a → button, then Cancel and the red close button,
    /// which has the keyboard, so Enter presses it and Escape cancels.
    pub fn openQuestion(self: *Popovers, at: Anchor, q: Question, answered: Answered) void {
        self.answered = answered;
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 10).?;
        c.gtk_widget_add_css_class(box, "nom-question");
        const head = c.gtk_label_new(q.title.ptr).?;
        c.gtk_widget_add_css_class(head, "nom-question-title");
        c.gtk_label_set_xalign(@ptrCast(head), 0);
        c.gtk_box_append(@ptrCast(box), head);
        const why = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        c.gtk_widget_add_css_class(why, "nom-question-line");
        c.gtk_box_append(@ptrCast(why), c.gtk_image_new_from_icon_name(q.icon.ptr).?);
        c.gtk_box_append(@ptrCast(why), c.gtk_label_new(q.line.ptr).?);
        if (q.show) {
            const show = self.answerButton(null, .show);
            c.gtk_button_set_icon_name(@ptrCast(show), "go-next-symbolic");
            c.gtk_widget_set_tooltip_text(show, "Show this pane");
            c.gtk_widget_add_css_class(show, "circular");
            c.gtk_widget_add_css_class(show, "nom-question-show");
            c.gtk_widget_set_valign(show, c.GTK_ALIGN_CENTER);
            c.gtk_box_append(@ptrCast(why), show);
        }
        c.gtk_widget_set_visible(why, @intFromBool(q.line.len > 0));
        c.gtk_box_append(@ptrCast(box), why);
        const buttons = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8).?;
        c.gtk_box_set_homogeneous(@ptrCast(buttons), 1);
        c.gtk_box_append(@ptrCast(buttons), self.answerButton("Cancel", null));
        const confirm = self.answerButton(q.button, .close);
        c.gtk_widget_add_css_class(confirm, "nom-close-confirm");
        c.gtk_box_append(@ptrCast(buttons), confirm);
        c.gtk_box_append(@ptrCast(box), buttons);
        self.openAsk(at, box);
        _ = c.gtk_widget_grab_focus(confirm);
    }

    /// A button of the question: null answers nothing, and only closes it.
    fn answerButton(self: *Popovers, label: ?[:0]const u8, answer: ?Answer) *c.GtkWidget {
        const b = if (label) |text| c.gtk_button_new_with_label(text.ptr).? else c.gtk_button_new().?;
        c.g_object_set_data(@ptrCast(b), answer_data, @ptrFromInt(if (answer) |held| @as(usize, @backingInt(held)) + 1 else 0));
        g.connect(b, "clicked", &questionAnswered, self);
        return b;
    }

    fn questionAnswered(button: *c.GtkButton, data: ?*anyopaque) callconv(.c) void {
        const self: *Popovers = @ptrCast(@alignCast(data));
        c.gtk_popover_popdown(@ptrCast(self.ask));
        const raw = @intFromPtr(c.g_object_get_data(@ptrCast(button), answer_data));
        const to = self.answered orelse return;
        if (raw != 0) to.func(to.ctx, @fromBackingInt(@intCast(raw - 1)));
    }

    pub fn openCard(self: *Popovers, at: Anchor, child: *c.GtkWidget, fades: bool) void {
        if (self.takesKeys()) return;
        c.gtk_popover_set_child(@ptrCast(self.card), child);
        if (c.gtk_widget_get_visible(self.card) == 0) style.fadeIn(self.card, fades);
        self.popup(self.card, at);
    }

    fn popup(self: *Popovers, popover: *c.GtkWidget, at: Anchor) void {
        var bounds: c.graphene_rect_t = undefined;
        if (c.gtk_widget_compute_bounds(at.widget, self.parent, &bounds) == 0) return;
        const point = if (at.point) |p| g.pointIn(at.widget, p, self.parent) orelse return else null;
        const o = bounds.origin;
        const s = bounds.size;
        const rect: c.GdkRectangle = if (point) |p|
            .{ .x = @intFromFloat(p[0]), .y = @intFromFloat(p[1]), .width = 1, .height = 1 }
        else if (at.trail)
            .{ .x = @intFromFloat(o.x + s.width - s.height), .y = @intFromFloat(o.y), .width = @intFromFloat(s.height), .height = @intFromFloat(s.height) }
        else
            .{ .x = @intFromFloat(o.x), .y = @intFromFloat(o.y), .width = @intFromFloat(s.width), .height = @intFromFloat(s.height) };
        c.gtk_popover_set_pointing_to(@ptrCast(popover), &rect);
        c.gtk_popover_set_position(@ptrCast(popover), at.side);
        c.gtk_popover_set_has_arrow(@ptrCast(popover), @intFromBool(at.arrow));
        c.gtk_widget_set_halign(popover, if (at.from_start) c.GTK_ALIGN_START else c.GTK_ALIGN_FILL);
        if (popover != self.card) self.opened_from = at.widget;
        if (popover != self.card and !self.takesKeys()) self.keep(c.gtk_root_get_focus(c.gtk_widget_get_root(self.parent)));
        c.gtk_popover_popup(@ptrCast(popover));
    }
};
