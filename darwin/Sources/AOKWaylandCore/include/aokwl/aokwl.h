/*
 * aokwl.h — AOKWayland native host core (portable C11, no libwayland needed).
 *
 * A small Wayland server: rootfs clients (any Linux filesystem: Devuan, Alpine,
 * Arch, native) connect to a unix socket and get one fullscreen output,
 * wl_shm buffers, xdg-shell windows, pointer/keyboard input. Frames are handed
 * to a presentation backend (the Darwin layer uploads them to a Metal texture;
 * tests use a memory/ppm sink).
 *
 * The core is single-threaded: call aokwl_server_step() from one thread (the
 * main thread on Darwin, driven by a CADisplayLink or a timer).
 */
#ifndef AOKWL_H
#define AOKWL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aokwl_server aokwl_server;

/* One presented frame. Pixels are 32-bit BGRA (little-endian: bytes B,G,R,A),
 * premultiplied or plain alpha from the client's wl_shm buffer, borrowed and
 * valid until the next aokwl_server_step()/resize/destroy. */
typedef struct aokwl_frame {
    const uint32_t *pixels;
    int width;
    int height;
    int stride;      /* in pixels */
    uint32_t serial; /* increments with every presented frame */
} aokwl_frame;

typedef struct aokwl_backend {
    void *ctx;
    /* New pixels are available (frame->serial changed). */
    void (*present)(void *ctx, const aokwl_frame *frame);
    /* The output size changed (aokwl_server_resize). */
    void (*resized)(void *ctx, int width, int height);
} aokwl_backend;

/* ---- server lifecycle ---------------------------------------------------- */
aokwl_server *aokwl_server_create(int width, int height);
void aokwl_server_destroy(aokwl_server *s);

/* Bind and listen on a unix socket path. An existing socket file at the path
 * is removed first. Returns 0 on success, -1 on failure (see error()). */
int aokwl_server_listen(aokwl_server *s, const char *socket_path);
const char *aokwl_server_error(const aokwl_server *s);

void aokwl_server_set_backend(aokwl_server *s, const aokwl_backend *backend);

/* Poll for client traffic and dispatch it. timeout_ms < 0 blocks until socket
 * activity; 0 returns immediately. Returns the number of messages dispatched,
 * or -1 on a poll error. */
int aokwl_server_step(aokwl_server *s, int timeout_ms);
/* Blocking loop until aokwl_server_stop(). */
void aokwl_server_run(aokwl_server *s);
void aokwl_server_stop(aokwl_server *s);

/* Resize the output; sends new xdg_toplevel.configure events to mapped
 * clients. Returns 0 on success. */
int aokwl_server_resize(aokwl_server *s, int width, int height);

int aokwl_server_client_count(const aokwl_server *s);
const aokwl_frame *aokwl_server_frame(const aokwl_server *s);
int aokwl_server_output_size(const aokwl_server *s, int *width, int *height);
/* The xkb keymap text (XKB_KEYMAP_FORMAT_TEXT_V1) the server sends in
 * wl_keyboard.keymap, and its length in bytes (no terminator). */
const char *aokwl_server_keymap(size_t *length);
/* The last wl_display.error the server sent to a client ("" if none; the
 * client is disconnected after one) and how many have been sent in total. */
const char *aokwl_server_last_protocol_error(const aokwl_server *s);
unsigned aokwl_server_protocol_error_count(const aokwl_server *s);

/* ---- input injection ----------------------------------------------------- */
/* Coordinates are in output pixels (0..width, 0..height). */
void aokwl_server_pointer_motion(aokwl_server *s, double x, double y);
/* Linux input button codes: 0x110 left, 0x111 right, 0x112 middle. */
void aokwl_server_pointer_button(aokwl_server *s, uint32_t button, int pressed);
/* axis: 0 vertical, 1 horizontal. value in "wheel clicks" (positive down/right). */
void aokwl_server_pointer_axis(aokwl_server *s, uint32_t axis, double value);
void aokwl_server_pointer_leave(aokwl_server *s);
/* evdev key codes (KEY_A = 30, KEY_ENTER = 28, ...). */
void aokwl_server_keyboard_key(aokwl_server *s, uint32_t keycode, int pressed);
/* Explicit modifier state (xkb modifier masks); also tracked from keys. */
void aokwl_server_keyboard_modifiers(aokwl_server *s, uint32_t depressed,
                                     uint32_t latched, uint32_t locked, uint32_t group);

/* ---- touch (wl_touch) ---------------------------------------------------- */
/* Events go to every client with a wl_touch object, on the focused surface. */
void aokwl_server_touch_down(aokwl_server *s, int32_t id, double x, double y);
void aokwl_server_touch_motion(aokwl_server *s, int32_t id, double x, double y);
void aokwl_server_touch_up(aokwl_server *s, int32_t id);
void aokwl_server_touch_cancel(aokwl_server *s);

/* ---- clipboard (wl_data_device_manager, version 3) ----------------------- */
/* Make UTF-8 `text` the selection for every client. It is offered as
 * text/plain;charset=utf-8, text/plain and UTF8_STRING; a client selection is
 * cancelled. Returns 0 on success. */
int aokwl_server_set_clipboard_text(aokwl_server *s, const char *text);
/* The clipboard text the host knows: what was last set, or what a client's
 * selection returned after aokwl_server_fetch_clipboard(). NULL when nothing
 * is known (see aokwl_server_clipboard_serial()). */
const char *aokwl_server_get_clipboard_text(aokwl_server *s, size_t *length);
/* Ask the client that owns the selection to send its text. The data arrives
 * asynchronously (read while stepping); 0 when requested or when the host's
 * own clipboard is already selected, -1 when nothing is selected or another
 * fetch is still in flight. */
int aokwl_server_fetch_clipboard(aokwl_server *s);
/* Increments whenever the known clipboard content changes (set by the host,
 * replaced by a client selection, or fetched). */
unsigned aokwl_server_clipboard_serial(const aokwl_server *s);

#ifdef __cplusplus
}
#endif

#endif /* AOKWL_H */
