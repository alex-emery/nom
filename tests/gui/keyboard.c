#define _GNU_SOURCE
#include "virtual-keyboard.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>
static struct wl_seat *seat;
static struct zwp_virtual_keyboard_manager_v1 *manager;
static void global(void *data, struct wl_registry *r, uint32_t id,
                   const char *name, uint32_t version) {
  if (!strcmp(name, "wl_seat") && !seat)
    seat = wl_registry_bind(r, id, &wl_seat_interface, 1);
  if (!strcmp(name, "zwp_virtual_keyboard_manager_v1"))
    manager =
        wl_registry_bind(r, id, &zwp_virtual_keyboard_manager_v1_interface, 1);
}
static void removed(void *d, struct wl_registry *r, uint32_t n) {
}
int main(void) {
  struct wl_display *d = wl_display_connect(NULL);
  if (!d)
    return 2;
  struct wl_registry *r = wl_display_get_registry(d);
  struct wl_registry_listener listener = {global, removed};
  wl_registry_add_listener(r, &listener, NULL);
  wl_display_roundtrip(d);
  if (!seat || !manager)
    return 3;
  struct xkb_context *ctx = xkb_context_new(0);
  struct xkb_rule_names names = {.layout = "us"};
  struct xkb_keymap *map = xkb_keymap_new_from_names(ctx, &names, 0);
  char *text = xkb_keymap_get_as_string(map, XKB_KEYMAP_FORMAT_TEXT_V1);
  size_t len = strlen(text) + 1;
  int fd = memfd_create("nom-gui-test-keymap", 0);
  if (fd < 0 || ftruncate(fd, len))
    return 4;
  if (write(fd, text, len) != (ssize_t)len)
    return 5;
  struct zwp_virtual_keyboard_v1 *k =
      zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(manager, seat);
  zwp_virtual_keyboard_v1_keymap(k, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, len);
  close(fd);
  free(text);
  wl_display_roundtrip(d);
  puts("READY");
  fflush(stdout);
  unsigned key, mods;
  char line[128];
  while (fgets(line, sizeof(line), stdin)) {
    int held = 0; // 1: press only, 2: release only, 0: press and release
    if (sscanf(line, "down %u %u", &key, &mods) == 2) {
      held = 1;
    } else if (sscanf(line, "up %u %u", &key, &mods) == 2) {
      held = 2;
    } else if (sscanf(line, "%u %u", &key, &mods) != 2) {
      return 6;
    }
    zwp_virtual_keyboard_v1_modifiers(k, mods, 0, 0, 0);
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    uint64_t ns = (uint64_t)t.tv_sec * 1000000000 + t.tv_nsec;
    if (held != 2)
      zwp_virtual_keyboard_v1_key(k, ns / 1000000, key,
                                  WL_KEYBOARD_KEY_STATE_PRESSED);
    if (held != 1)
      zwp_virtual_keyboard_v1_key(k, ns / 1000000, key,
                                  WL_KEYBOARD_KEY_STATE_RELEASED);
    wl_display_flush(d);
    printf("%u %llu\n", key, (unsigned long long)ns);
    fflush(stdout);
    if (wl_display_roundtrip(d) < 0)
      break;
  }
  zwp_virtual_keyboard_v1_destroy(k);
  wl_display_flush(d);
  wl_display_disconnect(d);
  return 0;
}
