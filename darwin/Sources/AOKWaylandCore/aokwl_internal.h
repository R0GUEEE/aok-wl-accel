/* aokwl_internal.h — internal structures and helpers of the AOKWayland core. */
#ifndef AOKWL_INTERNAL_H
#define AOKWL_INTERNAL_H

#include "aokwl/aokwl.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#define AOKWL_MAX_CLIENTS 64

struct aokwl_server;
struct awk_client;
struct awk_obj;
struct awk_iface;

/* ---- wire cursor --------------------------------------------------------- */
struct awk_cursor {
    const uint8_t *data;
    size_t len;   /* bytes available to this message */
    size_t pos;
    struct awk_client *cl;
    int fds_used;
};

uint32_t awk_rd_u32(struct awk_cursor *c);
int32_t awk_rd_i32(struct awk_cursor *c);
uint32_t awk_rd_obj(struct awk_cursor *c);
/* Reads a string into dst (truncated, NUL-terminated). Returns dst. */
char *awk_rd_str(struct awk_cursor *c, char *dst, size_t dstlen);
/* Reads an array: length into *len, pointer into *ptr (into the message). */
const void *awk_rd_array(struct awk_cursor *c, uint32_t *len);
int awk_rd_fd(struct awk_cursor *c);
void awk_rd_skip(struct awk_cursor *c, size_t n);

/* ---- objects ------------------------------------------------------------- */
struct awk_obj {
    uint32_t id;
    uint32_t version; /* protocol version this object was created at */
    const struct awk_iface *iface;
    void *data;
};

struct awk_iface {
    const char *name;
    int version;
    /* Returns 0 to keep the object, 1 when the handler destroyed it. */
    int (*request)(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                   struct awk_cursor *c);
    /* Frees obj->data when the object is destroyed or the client leaves. */
    void (*free_data)(struct awk_client *cl, struct awk_obj *obj);
    /* Number of requests the interface defines; an opcode at or beyond it is
     * a protocol error (wl_display.error, invalid method). 0 = unchecked. */
    int request_count;
};

/* protocol.c helpers used by the other protocol files */
struct awk_obj *awk_new_obj(struct awk_client *cl, uint32_t id, const struct awk_iface *iface,
                            void *data, uint32_t version);
void awk_destroy_with_data(struct awk_client *cl, struct awk_obj *obj);

/* object table per client: open-addressing hash on id, 0xffffffff = tombstone */
struct awk_objtab {
    struct awk_obj **slots;
    size_t cap; /* power of two */
    size_t count;
};

struct awk_obj *awk_obj_add(struct awk_client *cl, uint32_t id, const struct awk_iface *iface, void *data);
struct awk_obj *awk_obj_find(struct awk_client *cl, uint32_t id);
void awk_obj_remove(struct awk_client *cl, uint32_t id);
void awk_objtab_free(struct awk_objtab *t);

/* ---- client connection ---------------------------------------------------- */
struct awk_fdmsg {
    size_t end; /* byte offset in out[] where the message carrying the fd ends */
    int fd;
};

struct awk_client {
    struct awk_client *next;
    struct aokwl_server *s;
    int fd;
    bool dead;
    bool want_write;

    /* receive */
    uint8_t *in;
    size_t in_len, in_cap, in_off;
    int rfd[64];
    int rfd_count;
    int rfd_next;

    /* send */
    uint8_t *out;
    size_t out_len, out_cap, out_off;
    struct awk_fdmsg fdmsg[16];
    int fdmsg_count, fdmsg_sent;
    bool fd_part_sent;

    struct awk_objtab objs;
    uint32_t serial; /* next event serial for this client */
    size_t ev_start; /* offset of the event being built in out[] */

    /* protocol state */
    struct awk_obj *pointer;
    struct awk_obj *keyboard;
    struct awk_obj *touch;
    struct awk_surface *focused;      /* surface with keyboard focus */
    struct awk_surface *pointer_focus;
    bool pointer_entered;
    bool keyboard_entered;
};

/* ---- resources ------------------------------------------------------------ */
struct awk_pool {
    uint8_t *mem;
    size_t size;
    int refs;
};

struct awk_buffer {
    struct awk_obj *obj;
    struct awk_pool *pool;
    uint8_t *data;
    int width, height, stride;
    uint32_t format;
    bool released;
    int refs;
};

struct awk_frame_cb {
    struct awk_frame_cb *next;
    struct awk_obj *obj;
};

struct awk_subsurface {
    struct awk_obj *obj;
    struct awk_surface *surface;       /* the subordinate surface */
    struct awk_surface *parent;        /* its parent (NULL once detached) */
    int32_t x, y;
    struct awk_subsurface *next_sibling; /* in parent->children */
};

struct awk_surface {
    struct awk_obj *obj;
    struct awk_client *cl;
    uint32_t pending_buffer_id;     /* wl_buffer object id, 0 = none (detach) */
    bool attach_pending;            /* attach() seen since last commit */
    struct awk_buffer *current;     /* committed buffer (ref'd) */
    struct awk_frame_cb *frame_cbs;
    int32_t attach_x, attach_y;
    int32_t scale;
    bool mapped;
    struct awk_obj *xdg_surface;
    struct awk_obj *toplevel;
    struct awk_subsurface *sub;       /* this surface's subsurface role, or NULL */
    struct awk_subsurface *children;  /* subsurfaces whose parent is this surface */
};

struct awk_xdg_surface {
    struct awk_obj *obj;
    struct awk_surface *surface;
    struct awk_obj *toplevel;
    uint32_t configure_serial;
    bool configure_sent;
    bool acked;
};

struct awk_toplevel {
    struct awk_obj *obj;
    struct awk_xdg_surface *xdg;
    char *title;
    char *app_id;
};

struct awk_seat_client {
    struct awk_client *cl;
    struct awk_obj *obj;
};

/* ---- clipboard (wl_data_device_manager) ---------------------------------- */
#define AWK_MAX_MIMES 8
#define AWK_MIME_LEN 64

struct awk_data_source {
    struct awk_client *cl;   /* owner; NULL for the server's own (host) source */
    struct awk_obj *obj;     /* wl_data_source object (NULL for the host source) */
    char mimes[AWK_MAX_MIMES][AWK_MIME_LEN];
    int nmimes;
    uint32_t dnd_actions;    /* wl_data_source.set_actions (v3): actions the source allows */
};

/* one drag-and-drop session: source client -> offer on the target's data device */
struct awk_dnd {
    bool active;
    struct awk_client *source_cl;
    struct awk_data_source *source;
    struct awk_obj *offer_obj;            /* the wl_data_offer living in the target's table */
    struct awk_client *target_cl;
    struct awk_data_device *target_dev;
    uint32_t serial;
    uint32_t action;                      /* negotiated action (0 = none) */
    bool accepted;
    bool dropped;
};

struct awk_data_device {
    struct awk_data_device *next;
    struct awk_client *cl;
    struct awk_obj *obj;
    struct awk_obj *offer;   /* wl_data_offer object last sent to this device, or NULL */
};

struct awk_data_offer {
    struct awk_client *cl;
    struct awk_obj *obj;
    struct awk_data_source *source;
    struct awk_data_device *device;
};

/* ---- server --------------------------------------------------------------- */
struct aokwl_server {
    int width, height;
    uint32_t *pixels;
    int stride; /* pixels */
    uint32_t frame_serial;
    bool dirty; /* backbuffer changed since last present */

    int listen_fd;
    char socket_path[110];
    char error[256];

    struct awk_client *clients;
    struct aokwl_backend backend;
    struct aokwl_frame frame; /* what present() receives */

    bool running;
    bool stop_requested;

    /* seat state */
    double pointer_x, pointer_y;
    bool pointer_valid;
    uint32_t mods_depressed;
    uint32_t mods_latched;
    uint32_t mods_locked;
    uint32_t mods_group;
    struct awk_client *kbd_client;
    struct awk_surface *kbd_surface;
    uint32_t serial;

    /* last wl_display.error sent (for diagnostics / on-screen status) */
    char proto_error[160];
    uint32_t proto_error_code;
    uint32_t proto_error_count;

    /* drag and drop (wl_data_device.start_drag) */
    struct awk_dnd dnd;

    /* clipboard */
    struct awk_data_device *data_devices;
    struct awk_data_source *selection;   /* current selection owner, or NULL */
    struct awk_data_source server_clip;  /* the host's own selection source */
    char *clip_data;                     /* cached clipboard text (NUL-terminated) or NULL */
    size_t clip_len;
    unsigned clip_serial;
    int clip_pipe_fd;                    /* read end of an in-flight fetch, or -1 */
    char *clip_fetch_buf;
    size_t clip_fetch_len, clip_fetch_cap;
    bool selection_dirty;                /* broadcast the selection after dead clients are removed */
    uint32_t server_id_counter;          /* ids for server-created objects (wl_data_offer) */
};

/* time in milliseconds, monotonic */
uint32_t awk_now_ms(void);
/* next event serial (shared counter) */
uint32_t awk_next_serial(struct aokwl_server *s);

/* ---- events (core.c) ------------------------------------------------------ */
void awk_ev_begin(struct awk_client *cl, uint32_t obj_id, uint16_t opcode);
void awk_ev_u32(struct awk_client *cl, uint32_t v);
void awk_ev_i32(struct awk_client *cl, int32_t v);
void awk_ev_fixed(struct awk_client *cl, int32_t fixed); /* 24.8 */
void awk_ev_str(struct awk_client *cl, const char *s);
void awk_ev_array(struct awk_client *cl, const void *data, uint32_t len);
void awk_ev_end(struct awk_client *cl);
/* Ends the current event and attaches fd to it. Takes ownership of fd. */
void awk_ev_end_fd(struct awk_client *cl, int fd);

void awk_display_error(struct awk_client *cl, uint32_t obj_id, uint32_t code, const char *msg);
void awk_destroy_obj(struct awk_client *cl, struct awk_obj *obj);
void awk_flush(struct awk_client *cl);

/* ---- protocol files (protocol.c, xdg_shell.c, data_device.c, subcompositor.c) */
/* interface handlers and free hooks of the other protocol files */
int xdg_wm_base_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c);
int xdg_positioner_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                  struct awk_cursor *c);
void xdg_positioner_free_data(struct awk_client *cl, struct awk_obj *obj);
int xdg_surface_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c);
void xdg_surface_free_data(struct awk_client *cl, struct awk_obj *obj);
int xdg_toplevel_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                struct awk_cursor *c);
void xdg_toplevel_free_data(struct awk_client *cl, struct awk_obj *obj);
int xdg_popup_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                             struct awk_cursor *c);
int wl_data_device_manager_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                          struct awk_cursor *c);
int wl_data_source_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                  struct awk_cursor *c);
void data_source_free_data(struct awk_client *cl, struct awk_obj *obj);
int wl_data_device_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                  struct awk_cursor *c);
void data_device_free_data(struct awk_client *cl, struct awk_obj *obj);
int wl_data_offer_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                 struct awk_cursor *c);
void data_offer_free_data(struct awk_client *cl, struct awk_obj *obj);
int wl_subcompositor_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                    struct awk_cursor *c);
int wl_subsurface_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                 struct awk_cursor *c);
void subsurface_free_data(struct awk_client *cl, struct awk_obj *obj);

extern const struct awk_iface awk_wl_display_iface;
extern const struct awk_iface awk_wl_registry_iface;
extern const struct awk_iface awk_wl_callback_iface;
extern const struct awk_iface awk_wl_compositor_iface;
extern const struct awk_iface awk_wl_shm_iface;
extern const struct awk_iface awk_wl_shm_pool_iface;
extern const struct awk_iface awk_wl_buffer_iface;
extern const struct awk_iface awk_wl_region_iface;
extern const struct awk_iface awk_wl_surface_iface;
extern const struct awk_iface awk_wl_output_iface;
extern const struct awk_iface awk_wl_seat_iface;
extern const struct awk_iface awk_wl_pointer_iface;
extern const struct awk_iface awk_wl_keyboard_iface;
extern const struct awk_iface awk_wl_touch_iface;
extern const struct awk_iface awk_wl_data_device_manager_iface;
extern const struct awk_iface awk_wl_data_source_iface;
extern const struct awk_iface awk_wl_data_device_iface;
extern const struct awk_iface awk_wl_data_offer_iface;
extern const struct awk_iface awk_wl_subcompositor_iface;
extern const struct awk_iface awk_wl_subsurface_iface;
extern const struct awk_iface awk_xdg_wm_base_iface;
extern const struct awk_iface awk_xdg_positioner_iface;
extern const struct awk_iface awk_xdg_surface_iface;
extern const struct awk_iface awk_xdg_toplevel_iface;
extern const struct awk_iface awk_xdg_popup_iface;

/* protocol.c helpers used by core.c input functions and by surfaces */
void awk_focus_surface(struct awk_client *cl, struct awk_surface *surf);
void awk_send_configure(struct awk_client *cl, struct awk_surface *surf);
/* clipboard helpers: broadcast the current selection to all data devices (a
 * client source is skipped for its owner, whose offer becomes selection(NULL)),
 * note an owner that went away, and drain an in-flight clipboard fetch */
void awk_selection_broadcast(struct aokwl_server *s);
void awk_selection_owner_gone(struct aokwl_server *s, struct awk_data_source *src);
void awk_clipboard_on_readable(struct aokwl_server *s);
/* drag-and-drop progress hooks called from core.c input injection */
void awk_dnd_pointer_motion(struct aokwl_server *s, double x, double y);
void awk_dnd_pointer_button(struct aokwl_server *s, int pressed);

#endif /* AOKWL_INTERNAL_H */
