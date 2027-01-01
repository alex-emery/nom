//! The Uploads popover: Uploads and Clear over a row for each file, with its words and, for one on its way, its percent and pie, redrawn in place while the rows stay the same; six rows show and the rest scroll.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const uploads = @import("../desk/uploads.zig");
const hover_card = @import("hover_card.zig");

const rows_width = 288;
const shown_rows = 6;
const row_gap = 12;
const edge = 14;

const Cells = struct {
    serial: u64,
    index: usize,
    words: *c.GtkWidget,
    progress: *c.GtkWidget,

    fn set(self: Cells, row: uploads.Row) void {
        g.setText(self.words, row.state.words());
        g.setClass(self.words, "error", row.state == .failed);
        g.setVisible(self.progress, row.state == .uploading);
        if (row.state == .uploading) hover_card.setPercentPie(self.progress, row.state.uploading);
    }
};

pub const UploadsPopover = struct {
    alloc: std.mem.Allocator,
    pane: uploads.Pane,
    box: *c.GtkWidget,
    clear: *c.GtkWidget,
    scroller: *c.GtkWidget,
    list: *c.GtkWidget,
    more: *c.GtkWidget,
    shown: std.ArrayList(Cells) = .empty,

    pub fn init(alloc: std.mem.Allocator, pane: uploads.Pane) UploadsPopover {
        const box = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 8).?;
        c.gtk_widget_add_css_class(box, "nom-uploads");
        const head = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 8).?;
        const title = g.label("Uploads", "nom-card-title", 0);
        c.gtk_widget_set_hexpand(title, 1);
        const clear = c.gtk_button_new_with_label("Clear").?;
        c.gtk_widget_set_focusable(clear, 0);
        c.gtk_widget_add_css_class(clear, "pill");
        c.gtk_box_append(@ptrCast(head), title);
        c.gtk_box_append(@ptrCast(head), clear);
        const list = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, row_gap).?;
        c.gtk_widget_set_size_request(list, rows_width, -1);
        c.gtk_widget_set_margin_end(list, edge);
        const scroller = c.gtk_scrolled_window_new().?;
        c.gtk_widget_add_css_class(scroller, "nom-uploads-scroll");
        c.gtk_scrolled_window_set_policy(@ptrCast(scroller), c.GTK_POLICY_NEVER, c.GTK_POLICY_AUTOMATIC);
        c.gtk_scrolled_window_set_overlay_scrolling(@ptrCast(scroller), 0);
        c.gtk_scrolled_window_set_propagate_natural_height(@ptrCast(scroller), 1);
        c.gtk_scrolled_window_set_child(@ptrCast(scroller), list);
        const more = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 0).?;
        c.gtk_widget_add_css_class(more, "nom-uploads-more");
        const files = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 5).?;
        c.gtk_box_append(@ptrCast(files), scroller);
        c.gtk_box_append(@ptrCast(files), more);
        c.gtk_box_append(@ptrCast(box), head);
        c.gtk_box_append(@ptrCast(box), files);
        return .{ .alloc = alloc, .pane = pane, .box = g.ref(box), .clear = clear, .scroller = scroller, .list = list, .more = more };
    }

    pub fn deinit(self: *UploadsPopover) void {
        g.unref(self.box);
        self.shown.deinit(self.alloc);
    }

    pub fn draw(self: *UploadsPopover, rows: []const uploads.Row) void {
        if (!self.showsSame(rows)) self.rebuild(rows) catch return;
        for (rows, self.shown.items) |row, cells| cells.set(row);
        self.fit(rows.len);
        c.gtk_widget_set_sensitive(self.clear, @intFromBool(uploads.clearable(rows)));
    }

    fn showsSame(self: *const UploadsPopover, rows: []const uploads.Row) bool {
        if (rows.len != self.shown.items.len) return false;
        for (rows, self.shown.items) |row, cells| if (row.serial != cells.serial or row.index != cells.index) return false;
        return true;
    }

    fn rebuild(self: *UploadsPopover, rows: []const uploads.Row) !void {
        try self.shown.ensureTotalCapacity(self.alloc, rows.len);
        while (c.gtk_widget_get_first_child(self.list)) |child| c.gtk_box_remove(@ptrCast(self.list), child);
        self.shown.clearRetainingCapacity();
        for (rows) |row| self.shown.appendAssumeCapacity(self.append(row));
    }

    fn append(self: *UploadsPopover, row: uploads.Row) Cells {
        const line = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 10).?;
        const icon = c.gtk_image_new_from_icon_name(row.icon().ptr).?;
        c.gtk_widget_add_css_class(icon, "nom-upload-icon");
        c.gtk_widget_set_valign(icon, c.GTK_ALIGN_START);
        const text = c.gtk_box_new(c.GTK_ORIENTATION_VERTICAL, 0).?;
        c.gtk_widget_set_hexpand(text, 1);
        const name = g.label(row.name, "nom-upload-name", 1);
        c.gtk_label_set_ellipsize(@ptrCast(name), c.PANGO_ELLIPSIZE_MIDDLE);
        const words = hover_card.wrapped(g.label("", "nom-upload-words", 0), -1);
        c.gtk_label_set_max_width_chars(@ptrCast(words), 1);
        c.gtk_box_append(@ptrCast(text), name);
        c.gtk_box_append(@ptrCast(text), words);
        const progress = hover_card.percentPie(0);
        c.gtk_box_append(@ptrCast(line), icon);
        c.gtk_box_append(@ptrCast(line), text);
        c.gtk_box_append(@ptrCast(line), progress);
        c.gtk_box_append(@ptrCast(self.list), line);
        return .{ .serial = row.serial, .index = row.index, .words = words, .progress = progress };
    }

    fn fit(self: *UploadsPopover, count: usize) void {
        const scrolls = count > shown_rows;
        g.setVisible(self.more, scrolls);
        g.setClass(self.box, "nom-uploads-scrolls", scrolls);
        var height: c_int = 0;
        var row = c.gtk_widget_get_first_child(self.list);
        for (0..@min(count, shown_rows)) |i| {
            const held = row orelse break;
            var natural: c_int = 0;
            c.gtk_widget_measure(held, c.GTK_ORIENTATION_VERTICAL, rows_width, null, &natural, null, null);
            height += natural + if (i > 0) @as(c_int, row_gap) else 0;
            row = c.gtk_widget_get_next_sibling(held);
        }
        c.gtk_scrolled_window_set_max_content_height(@ptrCast(self.scroller), if (scrolls) height else -1);
    }
};
