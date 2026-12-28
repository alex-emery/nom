//! What leaves a pane by a drag: the content nom's other panes take and, for this computer's files, any app; and the label under the pointer, which Move Pane's drag shows too.
const std = @import("std");
const g = @import("gobject.zig");
const c = g.c;
const api = @import("../rex/api.zig");
const store_mod = @import("../desk/store.zig");
const drops = @import("../desk/drops.zig");

pub const Label = struct {
    box: *c.GtkWidget,
    icon: *c.GtkWidget,
    text: *c.GtkWidget,

    pub fn create() Label {
        const box = c.gtk_box_new(c.GTK_ORIENTATION_HORIZONTAL, 6).?;
        c.gtk_widget_add_css_class(box, "nom-carry");
        const icon = c.gtk_image_new().?;
        c.gtk_box_append(@ptrCast(box), icon);
        const text = c.gtk_label_new("").?;
        c.gtk_label_set_ellipsize(@ptrCast(text), c.PANGO_ELLIPSIZE_END);
        c.gtk_label_set_max_width_chars(@ptrCast(text), 32);
        c.gtk_box_append(@ptrCast(box), text);
        return .{ .box = box, .icon = icon, .text = text };
    }
};

pub const Lift = struct {
    content: *c.GdkContentProvider,
    picture: *c.GtkWidget,

    pub fn create(arena: std.mem.Allocator, lifted: drops.Lifted, from: *const store_mod.Host) !Lift {
        const text = try api.payload(arena, lifted);
        const files = if (lifted.leavesNom(from)) try filesContent(arena, lifted.items) else null;
        var parts = [_][*c]c.GdkContentProvider{ g.bytesContent(text), files };
        const content = if (files != null) c.gdk_content_provider_new_union(&parts, parts.len).? else parts[0];
        return .{ .content = content, .picture = @ptrCast(@alignCast(c.g_object_ref_sink(picture(lifted)))) };
    }

    pub fn deinit(self: Lift) void {
        g.unref(self.content);
        g.unref(self.picture);
    }
};

fn filesContent(arena: std.mem.Allocator, items: []const store_mod.Item) !*c.GdkContentProvider {
    var list: ?*c.GSList = null;
    defer c.g_slist_free_full(list, &c.g_object_unref);
    for (items) |item| list = c.g_slist_append(list, c.g_file_new_for_path((try arena.dupeSentinel(u8, item.path.?, 0)).ptr));
    const files = c.gdk_file_list_new_from_list(list);
    defer c.g_boxed_free(c.gdk_file_list_get_type(), files);
    return c.gdk_content_provider_new_typed(c.gdk_file_list_get_type(), files).?;
}

fn picture(lifted: drops.Lifted) *c.GtkWidget {
    const label = Label.create();
    const folder = lifted.items.len == 1 and lifted.items[0].kind == .directory;
    g.setIcon(label.icon, if (folder) "folder-symbolic" else "text-x-generic-symbolic");
    var buf: [32]u8 = undefined;
    g.setText(label.text, lifted.caption(&buf));
    return label.box;
}
