#include "virtual-pointer.h"
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <wayland-client.h>
static struct wl_seat *seat;
static struct zwlr_virtual_pointer_manager_v1 *manager;
static void global(void *d, struct wl_registry *r, uint32_t id, const char *n,
                   uint32_t v) {
  if (!strcmp(n, "wl_seat") && !seat)
    seat = wl_registry_bind(r, id, &wl_seat_interface, 1);
  if (!strcmp(n, "zwlr_virtual_pointer_manager_v1"))
    manager =
        wl_registry_bind(r, id, &zwlr_virtual_pointer_manager_v1_interface, 1);
}
static void removed(void *d, struct wl_registry *r, uint32_t id) {}
int main() {
  struct wl_display *d = wl_display_connect(NULL);
  if (!d)
    return 1;
  struct wl_registry *r = wl_display_get_registry(d);
  struct wl_registry_listener l = {global, removed};
  wl_registry_add_listener(r, &l, NULL);
  if (wl_display_roundtrip(d) < 0)
    return 3;
  if (!seat || !manager)
    return 2;
  struct zwlr_virtual_pointer_v1 *p =
      zwlr_virtual_pointer_manager_v1_create_virtual_pointer(manager, seat);
  if (wl_display_roundtrip(d) < 0)
    return 4;
  puts("READY");
  fflush(stdout);
  char line[100];
  unsigned last_x = 0, last_y = 0;
  while (fgets(line, sizeof line, stdin)) {
    unsigned x, y, w, h, b, state;
    int n;
    double pixels;
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) < 0) {
      perror("clock_gettime");
      return 5;
    }
    uint32_t time_ms = (uint32_t)((uint64_t)now.tv_sec * 1000 +
                                  (uint64_t)now.tv_nsec / 1000000);
    if (sscanf(line, "move %u %u %u %u", &x, &y, &w, &h) == 4) {
      if (x == last_x && y == last_y && w > 1) {
        /* An absolute motion to the pixel the pointer already occupies is
           collapsed by the compositor, so GTK never sees a motion event and
           keeps its pointer focus on the pre-layout-change target; a later
           press is then delivered to the wrong widget. Nudge to a
           neighboring pixel first so every move yields a real motion. */
        unsigned nudge_x = x > 0 ? x - 1 : x + 1;
        zwlr_virtual_pointer_v1_motion_absolute(p, time_ms, nudge_x, y, w, h);
        zwlr_virtual_pointer_v1_frame(p);
      }
      zwlr_virtual_pointer_v1_motion_absolute(p, time_ms, x, y, w, h);
      last_x = x;
      last_y = y;
    }
    else if (sscanf(line, "button %u %u", &b, &state) == 2)
      zwlr_virtual_pointer_v1_button(p, time_ms, b, state);
    else if (sscanf(line, "wheel %d", &n) == 1) {
      zwlr_virtual_pointer_v1_axis(p, time_ms, 0, wl_fixed_from_int(n * 10));
      zwlr_virtual_pointer_v1_axis_discrete(p, time_ms, 0,
                                            wl_fixed_from_int(n * 10), n);
    } else if (sscanf(line, "finger %lf", &pixels) == 1) {
      zwlr_virtual_pointer_v1_axis(p, time_ms, 0, wl_fixed_from_double(pixels));
      zwlr_virtual_pointer_v1_axis_source(p, WL_POINTER_AXIS_SOURCE_FINGER);
    } else if (!strcmp(line, "lift\n")) {
      zwlr_virtual_pointer_v1_axis_stop(p, time_ms, 0);
      zwlr_virtual_pointer_v1_axis_source(p, WL_POINTER_AXIS_SOURCE_FINGER);
    }
    zwlr_virtual_pointer_v1_frame(p);
    wl_display_roundtrip(d);
    puts("ok");
    fflush(stdout);
  }
  zwlr_virtual_pointer_v1_destroy(p);
  wl_display_flush(d);
  wl_display_disconnect(d);
}
