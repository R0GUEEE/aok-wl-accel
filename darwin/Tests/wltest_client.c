/* wltest_client.c — a real libwayland-client program for testing the
 * AOKWayland host core: wl_shm + xdg-shell, draws a red/green frame, prints
 * every event it receives. Build needs wayland-client and the generated
 * xdg-shell client protocol (see tests/test-darwin-core.sh).
 *
 *   wltest_client /absolute/socket/path
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

#include <wayland-client.h>
#include "xdg-shell-client-protocol.h"

static struct wl_display *g_display;
static struct wl_compositor *g_compositor;
static struct wl_shm *g_shm;
static struct wl_seat *g_seat;
static struct wl_keyboard *g_keyboard;
static struct wl_pointer *g_pointer;
static struct xdg_wm_base *g_wm_base;

static struct wl_surface *g_surface;
static struct xdg_surface *g_xdg_surface;
static struct xdg_toplevel *g_toplevel;

static int g_cfg_w, g_cfg_h;
static int g_drew;

static void kbd_keymap(void *data, struct wl_keyboard *kb, uint32_t format, int32_t fd, uint32_t size) {
    (void) data; (void) kb;
    char head[24] = {0};
    void *m = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
    if (m != MAP_FAILED) {
        memcpy(head, m, size < sizeof(head) - 1 ? size : sizeof(head) - 1);
        munmap(m, size);
    }
    close(fd);
    printf("keymap format=%u size=%u head=%s\n", format, size, head);
    fflush(stdout);
}
static void kbd_enter(void *data, struct wl_keyboard *kb, uint32_t serial, struct wl_surface *s, struct wl_array *keys) {
    (void) data; (void) kb; (void) keys;
    printf("keyboard-enter serial=%u surface=%s\n", serial, s ? "yes" : "null");
    fflush(stdout);
}
static void kbd_leave(void *data, struct wl_keyboard *kb, uint32_t serial, struct wl_surface *s) {
    (void) data; (void) kb; (void) serial; (void) s;
    printf("keyboard-leave\n");
    fflush(stdout);
}
static void kbd_key(void *data, struct wl_keyboard *kb, uint32_t serial, uint32_t time, uint32_t key, uint32_t state) {
    (void) data; (void) kb; (void) serial; (void) time;
    printf("key code=%u state=%u\n", key, state);
    fflush(stdout);
}
static void kbd_modifiers(void *data, struct wl_keyboard *kb, uint32_t serial, uint32_t dep, uint32_t lat, uint32_t lock, uint32_t group) {
    (void) data; (void) kb; (void) serial;
    printf("modifiers dep=%u lat=%u lock=%u group=%u\n", dep, lat, lock, group);
    fflush(stdout);
}
static void kbd_repeat_info(void *data, struct wl_keyboard *kb, int32_t rate, int32_t delay) {
    (void) data; (void) kb;
    printf("repeat-info rate=%d delay=%d\n", rate, delay);
    fflush(stdout);
}
static const struct wl_keyboard_listener keyboard_listener = {
    .keymap = kbd_keymap, .enter = kbd_enter, .leave = kbd_leave,
    .key = kbd_key, .modifiers = kbd_modifiers, .repeat_info = kbd_repeat_info,
};

static void ptr_enter(void *data, struct wl_pointer *p, uint32_t serial, struct wl_surface *s, wl_fixed_t x, wl_fixed_t y) {
    (void) data; (void) p; (void) serial; (void) s;
    printf("pointer-enter x=%.2f y=%.2f\n", wl_fixed_to_double(x), wl_fixed_to_double(y));
    fflush(stdout);
}
static void ptr_leave(void *data, struct wl_pointer *p, uint32_t serial, struct wl_surface *s) {
    (void) data; (void) p; (void) serial; (void) s;
    printf("pointer-leave\n");
    fflush(stdout);
}
static void ptr_motion(void *data, struct wl_pointer *p, uint32_t time, wl_fixed_t x, wl_fixed_t y) {
    (void) data; (void) p; (void) time;
    printf("pointer-motion x=%.2f y=%.2f\n", wl_fixed_to_double(x), wl_fixed_to_double(y));
    fflush(stdout);
}
static void ptr_button(void *data, struct wl_pointer *p, uint32_t serial, uint32_t time, uint32_t button, uint32_t state) {
    (void) data; (void) p; (void) serial; (void) time;
    printf("pointer-button button=%u state=%u\n", button, state);
    fflush(stdout);
}
static void ptr_axis(void *data, struct wl_pointer *p, uint32_t time, uint32_t axis, wl_fixed_t value) {
    (void) data; (void) p; (void) time;
    printf("pointer-axis axis=%u value=%.2f\n", axis, wl_fixed_to_double(value));
    fflush(stdout);
}
static void ptr_frame(void *data, struct wl_pointer *p) { (void) data; (void) p; printf("pointer-frame\n"); fflush(stdout); }
static void ptr_axis_source(void *data, struct wl_pointer *p, uint32_t s) { (void) data; (void) p; (void) s; }
static void ptr_axis_stop(void *data, struct wl_pointer *p, uint32_t t, uint32_t a) { (void) data; (void) p; (void) t; (void) a; }
static void ptr_axis_discrete(void *data, struct wl_pointer *p, uint32_t a, int32_t d) { (void) data; (void) p; (void) a; (void) d; }
static const struct wl_pointer_listener pointer_listener = {
    .enter = ptr_enter, .leave = ptr_leave, .motion = ptr_motion, .button = ptr_button,
    .axis = ptr_axis, .frame = ptr_frame, .axis_source = ptr_axis_source,
    .axis_stop = ptr_axis_stop, .axis_discrete = ptr_axis_discrete,
};

static void seat_caps(void *data, struct wl_seat *seat, uint32_t caps) {
    (void) data;
    printf("seat capabilities=%u\n", caps);
    fflush(stdout);
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !g_keyboard) {
        g_keyboard = wl_seat_get_keyboard(seat);
        wl_keyboard_add_listener(g_keyboard, &keyboard_listener, NULL);
    }
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !g_pointer) {
        g_pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(g_pointer, &pointer_listener, NULL);
    }
}
static void seat_name(void *data, struct wl_seat *seat, const char *name) {
    (void) data; (void) seat;
    printf("seat name=%s\n", name);
    fflush(stdout);
}
static const struct wl_seat_listener seat_listener = {.capabilities = seat_caps, .name = seat_name};

static void cb_done(void *data, struct wl_callback *cb, uint32_t t) {
    (void) data; (void) t;
    printf("frame-done\n");
    fflush(stdout);
    wl_callback_destroy(cb);
}
static const struct wl_callback_listener callback_listener = {.done = cb_done};

static void buf_release(void *data, struct wl_buffer *b) {
    (void) data; (void) b;
    printf("buffer-release\n");
    fflush(stdout);
}
static const struct wl_buffer_listener buffer_listener = {.release = buf_release};

static int create_shm_fd(size_t size) {
    int fd = memfd_create("wltest-shm", MFD_CLOEXEC);
    if (fd < 0) {
        char tmpl[] = "/tmp/wltest-shm-XXXXXX";
        fd = mkstemp(tmpl);
        if (fd >= 0) unlink(tmpl);
    }
    if (fd < 0) return -1;
    if (ftruncate(fd, (off_t) size) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static void draw_frame(void) {
    int W = g_cfg_w > 0 ? g_cfg_w : 256;
    int H = g_cfg_h > 0 ? g_cfg_h : 192;
    size_t size = (size_t)W * (size_t)H * 4;
    int fd = create_shm_fd(size);
    if (fd < 0) return;
    uint32_t *px = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (px == MAP_FAILED) {
        close(fd);
        return;
    }
    for (int y = 0; y < H; y++) {
        for (int x = 0; x < W; x++) {
            px[y * W + x] = (x < W / 2) ? 0xFFFF0000u : 0xFF00FF00u; /* ARGB8888 premultiplied */
        }
    }
    munmap(px, size);
    struct wl_shm_pool *pool = wl_shm_create_pool(g_shm, fd, (int32_t) size);
    close(fd);
    struct wl_buffer *buffer = wl_shm_pool_create_buffer(pool, 0, W, H, W * 4, WL_SHM_FORMAT_ARGB8888);
    wl_buffer_add_listener(buffer, &buffer_listener, NULL);
    wl_surface_attach(g_surface, buffer, 0, 0);
    wl_surface_damage(g_surface, 0, 0, W, H);
    struct wl_callback *cb = wl_surface_frame(g_surface);
    wl_callback_add_listener(cb, &callback_listener, NULL);
    wl_surface_commit(g_surface);
    wl_display_flush(g_display);
    printf("drew %dx%d\n", W, H);
    fflush(stdout);
}

static void xs_configure(void *data, struct xdg_surface *xs, uint32_t serial) {
    (void) data;
    printf("surface-configure serial=%u\n", serial);
    fflush(stdout);
    xdg_surface_ack_configure(xs, serial);
    if (!g_drew) {
        g_drew = 1;
        draw_frame();
    }
}
static const struct xdg_surface_listener xdg_surface_listener = {.configure = xs_configure};

static void tl_configure(void *data, struct xdg_toplevel *tl, int32_t w, int32_t h, struct wl_array *states) {
    (void) data; (void) tl; (void) states;
    printf("toplevel-configure w=%d h=%d\n", w, h);
    fflush(stdout);
    g_cfg_w = w;
    g_cfg_h = h;
}
static void tl_close(void *data, struct xdg_toplevel *tl) { (void) data; (void) tl; printf("toplevel-close\n"); fflush(stdout); }
static void tl_bounds(void *data, struct xdg_toplevel *tl, int32_t w, int32_t h) { (void) data; (void) tl; (void) w; (void) h; }
static void tl_caps(void *data, struct xdg_toplevel *tl, struct wl_array *c) { (void) data; (void) tl; (void) c; }
static const struct xdg_toplevel_listener toplevel_listener = {
    .configure = tl_configure, .close = tl_close, .configure_bounds = tl_bounds, .wm_capabilities = tl_caps,
};

static void wm_ping(void *data, struct xdg_wm_base *b, uint32_t serial) {
    (void) data;
    printf("wm-ping\n");
    xdg_wm_base_pong(b, serial);
}
static const struct xdg_wm_base_listener wm_base_listener = {.ping = wm_ping};

static void reg_global(void *data, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t version) {
    (void) data;
    printf("global %u %s v%u\n", name, iface, version);
    fflush(stdout);
    if (!strcmp(iface, "wl_compositor")) {
        g_compositor = wl_registry_bind(reg, name, &wl_compositor_interface, version < 4 ? version : 4);
    } else if (!strcmp(iface, "wl_shm")) {
        g_shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
    } else if (!strcmp(iface, "wl_seat")) {
        g_seat = wl_registry_bind(reg, name, &wl_seat_interface, version < 5 ? version : 5);
        wl_seat_add_listener(g_seat, &seat_listener, NULL);
    } else if (!strcmp(iface, "wl_output")) {
        wl_registry_bind(reg, name, &wl_output_interface, version < 2 ? version : 2);
    } else if (!strcmp(iface, "xdg_wm_base")) {
        g_wm_base = wl_registry_bind(reg, name, &xdg_wm_base_interface, 1);
        xdg_wm_base_add_listener(g_wm_base, &wm_base_listener, NULL);
    }
}
static void reg_remove(void *data, struct wl_registry *reg, uint32_t name) { (void) data; (void) reg; (void) name; }
static const struct wl_registry_listener registry_listener = {.global = reg_global, .global_remove = reg_remove};

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: wltest_client /absolute/socket\n");
        return 2;
    }
    g_display = wl_display_connect(argv[1]);
    if (!g_display) {
        fprintf(stderr, "connect %s failed: %s\n", argv[1], strerror(errno));
        return 1;
    }
    printf("connected\n");
    struct wl_registry *reg = wl_display_get_registry(g_display);
    wl_registry_add_listener(reg, &registry_listener, NULL);
    wl_display_roundtrip(g_display); /* globals + seat capabilities + keymap */
    if (!g_compositor || !g_shm || !g_wm_base) {
        fprintf(stderr, "missing globals (compositor=%p shm=%p wm=%p)\n", (void *) g_compositor,
                (void *) g_shm, (void *) g_wm_base);
        return 1;
    }
    g_surface = wl_compositor_create_surface(g_compositor);
    g_xdg_surface = xdg_wm_base_get_xdg_surface(g_wm_base, g_surface);
    xdg_surface_add_listener(g_xdg_surface, &xdg_surface_listener, NULL);
    g_toplevel = xdg_surface_get_toplevel(g_xdg_surface);
    xdg_toplevel_add_listener(g_toplevel, &toplevel_listener, NULL);
    xdg_toplevel_set_title(g_toplevel, "wltest");
    xdg_toplevel_set_app_id(g_toplevel, "aokwl.wltest");
    wl_surface_commit(g_surface);
    wl_display_flush(g_display);
    printf("created-surface\n");
    fflush(stdout);

    /* pump for a few seconds; the server injects input and a resize */
    int fd = wl_display_get_fd(g_display);
    for (int i = 0; i < 60; i++) {
        while (wl_display_prepare_read(g_display) != 0)
            wl_display_dispatch_pending(g_display);
        wl_display_flush(g_display);
        struct pollfd pfd = {.fd = fd, .events = POLLIN};
        int pr = poll(&pfd, 1, 50);
        if (pr > 0 && (pfd.revents & POLLIN)) {
            wl_display_read_events(g_display);
        } else {
            wl_display_cancel_read(g_display);
        }
        wl_display_dispatch_pending(g_display);
    }
    printf("client-done\n");
    fflush(stdout);
    wl_display_disconnect(g_display);
    return 0;
}
