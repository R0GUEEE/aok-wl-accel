/* protocol.c — Wayland protocol objects of the AOKWayland host core:
 * wl_display/registry/callback, wl_compositor/surface/region, wl_shm/
 * shm_pool/buffer, wl_seat/pointer/keyboard, wl_output, xdg_wm_base/
 * positioner/surface/toplevel/popup. Opcodes and signatures follow
 * wayland.xml (1.23) and xdg-shell.xml (stable). */
#define _POSIX_C_SOURCE 200809L
#include "aokwl_internal.h"
#include "keymap_us.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

/* ---- small utilities ------------------------------------------------------ */
static struct awk_obj *new_obj(struct awk_client *cl, uint32_t id, const struct awk_iface *iface,
                               void *data, uint32_t version) {
    struct awk_obj *o = awk_obj_add(cl, id, iface, data);
    if (!o) return NULL;
    o->version = version ? version : 1;
    return o;
}

static void destroy_with_data(struct awk_client *cl, struct awk_obj *obj) {
    if (!obj) return;
    if (obj->iface && obj->iface->free_data) obj->iface->free_data(cl, obj);
    awk_destroy_obj(cl, obj);
}

/* ---- wl_display ----------------------------------------------------------- */
struct awk_global {
    uint32_t name;
    const char *iface;
    uint32_t version;
};

static const struct awk_global aokwl_globals[] = {
    {1, "wl_compositor", 4},
    {2, "wl_shm", 1},
    {3, "wl_seat", 5},
    {4, "wl_output", 2},
    {5, "xdg_wm_base", 2},
};

static int wl_display_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                              struct awk_cursor *c) {
    (void) obj;
    switch (opcode) {
    case 0: { /* sync(new_id callback) */
        uint32_t cb = awk_rd_obj(c);
        struct awk_obj *o = new_obj(cl, cb, &awk_wl_callback_iface, NULL, 1);
        if (!o) return 0;
        awk_ev_begin(cl, cb, 0); /* wl_callback.done */
        awk_ev_u32(cl, awk_next_serial(cl->s));
        awk_ev_end(cl);
        awk_destroy_obj(cl, o);
        return 0;
    }
    case 1: { /* get_registry(new_id registry) */
        uint32_t reg = awk_rd_obj(c);
        struct awk_obj *o = new_obj(cl, reg, &awk_wl_registry_iface, NULL, 1);
        if (!o) return 0;
        for (size_t i = 0; i < sizeof(aokwl_globals) / sizeof(aokwl_globals[0]); i++) {
            awk_ev_begin(cl, reg, 0); /* wl_registry.global */
            awk_ev_u32(cl, aokwl_globals[i].name);
            awk_ev_str(cl, aokwl_globals[i].iface);
            awk_ev_u32(cl, aokwl_globals[i].version);
            awk_ev_end(cl);
        }
        return 0;
    }
    default:
        return 0;
    }
}

/* ---- wl_registry ---------------------------------------------------------- */
static int wl_registry_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c) {
    (void) obj;
    if (opcode != 0) return 0;
    uint32_t name = awk_rd_u32(c);
    char ifname[64];
    awk_rd_str(c, ifname, sizeof(ifname));
    uint32_t version = awk_rd_u32(c);
    uint32_t id = awk_rd_obj(c);
    struct aokwl_server *s = cl->s;
    switch (name) {
    case 1: { /* wl_compositor */
        if (version > 4) version = 4;
        if (version < 1) version = 1;
        new_obj(cl, id, &awk_wl_compositor_iface, NULL, version);
        break;
    }
    case 2: { /* wl_shm */
        struct awk_obj *o = new_obj(cl, id, &awk_wl_shm_iface, NULL, 1);
        if (!o) break;
        awk_ev_begin(cl, id, 0); /* wl_shm.format */
        awk_ev_u32(cl, 0); /* ARGB8888 */
        awk_ev_end(cl);
        awk_ev_begin(cl, id, 0);
        awk_ev_u32(cl, 1); /* XRGB8888 */
        awk_ev_end(cl);
        break;
    }
    case 3: { /* wl_seat */
        if (version > 5) version = 5;
        if (version < 1) version = 1;
        struct awk_obj *o = new_obj(cl, id, &awk_wl_seat_iface, NULL, version);
        if (!o) break;
        awk_ev_begin(cl, id, 0); /* wl_seat.capabilities: pointer|keyboard */
        awk_ev_u32(cl, 3);
        awk_ev_end(cl);
        if (version >= 2) {
            awk_ev_begin(cl, id, 1); /* wl_seat.name */
            awk_ev_str(cl, "seat0");
            awk_ev_end(cl);
        }
        break;
    }
    case 4: { /* wl_output */
        if (version > 2) version = 2;
        if (version < 1) version = 1;
        struct awk_obj *o = new_obj(cl, id, &awk_wl_output_iface, NULL, version);
        if (!o) break;
        awk_ev_begin(cl, id, 0); /* geometry */
        awk_ev_i32(cl, 0);
        awk_ev_i32(cl, 0);
        awk_ev_i32(cl, 270); /* ~physical mm for a phone-sized panel at this pixel size */
        awk_ev_i32(cl, 120);
        awk_ev_i32(cl, 0); /* unknown subpixel */
        awk_ev_str(cl, "AOK");
        awk_ev_str(cl, "Wayland");
        awk_ev_i32(cl, 0); /* normal transform */
        awk_ev_end(cl);
        awk_ev_begin(cl, id, 1); /* mode: current|preferred */
        awk_ev_u32(cl, 3);
        awk_ev_i32(cl, s->width);
        awk_ev_i32(cl, s->height);
        awk_ev_i32(cl, 60000);
        awk_ev_end(cl);
        if (version >= 2) {
            awk_ev_begin(cl, id, 3); /* scale */
            awk_ev_i32(cl, 1);
            awk_ev_end(cl);
            awk_ev_begin(cl, id, 2); /* done */
            awk_ev_end(cl);
        }
        break;
    }
    case 5: { /* xdg_wm_base */
        if (version > 2) version = 2;
        if (version < 1) version = 1;
        new_obj(cl, id, &awk_xdg_wm_base_iface, NULL, version);
        break;
    }
    default:
        break;
    }
    (void) ifname;
    return 0;
}

static int wl_callback_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c) {
    (void) cl; (void) obj; (void) opcode; (void) c;
    return 0;
}

/* ---- wl_compositor / wl_region -------------------------------------------- */
static void surface_free_data(struct awk_client *cl, struct awk_obj *obj);

static int wl_compositor_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                 struct awk_cursor *c) {
    (void) obj;
    switch (opcode) {
    case 0: { /* create_surface(new_id id) */
        uint32_t id = awk_rd_obj(c);
        struct awk_surface *surf = calloc(1, sizeof(*surf));
        if (!surf) return 0;
        surf->cl = cl;
        surf->scale = 1;
        struct awk_obj *o = new_obj(cl, id, &awk_wl_surface_iface, surf, obj->version);
        if (!o) {
            free(surf);
            return 0;
        }
        surf->obj = o;
        return 0;
    }
    case 1: { /* create_region(new_id id) */
        uint32_t id = awk_rd_obj(c);
        new_obj(cl, id, &awk_wl_region_iface, NULL, 1);
        return 0;
    }
    default:
        return 0;
    }
}

static int wl_region_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                             struct awk_cursor *c) {
    (void) c;
    switch (opcode) {
    case 0:
        destroy_with_data(cl, obj);
        return 1;
    default:
        return 0; /* add / subtract: accepted and ignored */
    }
}

/* ---- wl_shm / wl_shm_pool / wl_buffer ------------------------------------- */
static void pool_release(struct awk_pool *pool) {
    if (!pool) return;
    if (--pool->refs == 0) {
        if (pool->mem) munmap(pool->mem, pool->size);
        free(pool);
    }
}

static void pool_free_data(struct awk_client *cl, struct awk_obj *obj) {
    (void) cl;
    struct awk_pool *pool = obj->data;
    obj->data = NULL;
    pool_release(pool);
}

static void buffer_unref(struct awk_buffer *b) {
    if (!b) return;
    if (--b->refs == 0) {
        pool_release(b->pool);
        free(b);
    }
}

static void buffer_free_data(struct awk_client *cl, struct awk_obj *obj) {
    (void) cl;
    struct awk_buffer *b = obj->data;
    obj->data = NULL;
    if (b) {
        b->obj = NULL;
        buffer_unref(b);
    }
}

static int wl_shm_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                          struct awk_cursor *c) {
    (void) obj;
    switch (opcode) {
    case 0: { /* create_pool(new_id id, fd fd, int size) */
        uint32_t id = awk_rd_obj(c);
        int32_t size = awk_rd_i32(c);
        int fd = awk_rd_fd(c);
#ifdef AOKWL_TEST_HOOKS
        if (fd < 0) {
            const char *tf = getenv("AOKWL_TEST_SHM_FILE");
            if (tf && *tf) fd = open(tf, O_RDONLY);
        }
#endif
        struct awk_pool *pool = calloc(1, sizeof(*pool));
        if (!pool) {
            if (fd >= 0) close(fd);
            return 0;
        }
        pool->refs = 1;
        if (fd >= 0 && size > 0) {
            pool->size = (size_t)size;
            void *mem = mmap(NULL, pool->size, PROT_READ, MAP_SHARED, fd, 0);
            if (mem != MAP_FAILED) pool->mem = mem;
        }
        if (fd >= 0) close(fd);
        struct awk_obj *o = new_obj(cl, id, &awk_wl_shm_pool_iface, pool, 1);
        if (!o) {
            pool_release(pool);
            return 0;
        }
        if (!pool->mem) {
            awk_display_error(cl, obj->id, 2 /* invalid_fd */, "wl_shm pool: cannot map fd");
        }
        return 0;
    }
    case 1: /* release (since 2) */
        destroy_with_data(cl, obj);
        return 1;
    default:
        return 0;
    }
}

static int wl_shm_pool_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c) {
    struct awk_pool *pool = obj->data;
    switch (opcode) {
    case 0: { /* create_buffer(new_id id, int offset, int w, int h, int stride, uint format) */
        uint32_t id = awk_rd_obj(c);
        int32_t offset = awk_rd_i32(c);
        int32_t w = awk_rd_i32(c);
        int32_t h = awk_rd_i32(c);
        int32_t stride = awk_rd_i32(c);
        uint32_t format = awk_rd_u32(c);
        if (format != 0 && format != 1) {
            awk_display_error(cl, obj->id, 0 /* bad_format */, "wl_shm: unsupported format");
            return 0;
        }
        if (w <= 0 || h <= 0 || stride < w * 4 || (stride & 3) != 0) {
            awk_display_error(cl, obj->id, 1 /* invalid_stride */, "wl_shm: invalid size/stride");
            return 0;
        }
        if (!pool || !pool->mem || offset < 0 || (size_t)offset > pool->size ||
            (size_t)stride * (size_t)h > pool->size - (size_t)offset) {
            awk_display_error(cl, obj->id, 1 /* invalid_stride */, "wl_shm: buffer outside pool");
            return 0;
        }
        struct awk_buffer *b = calloc(1, sizeof(*b));
        if (!b) return 0;
        b->pool = pool;
        pool->refs++;
        b->data = pool->mem + offset;
        b->width = w;
        b->height = h;
        b->stride = stride;
        b->format = format;
        b->refs = 1;
        struct awk_obj *o = new_obj(cl, id, &awk_wl_buffer_iface, b, 1);
        if (!o) {
            buffer_unref(b);
            return 0;
        }
        b->obj = o;
        return 0;
    }
    case 1: /* destroy */
        destroy_with_data(cl, obj);
        return 1;
    case 2: /* resize(int size) */
        awk_rd_i32(c);
        return 0;
    default:
        return 0;
    }
}

static int wl_buffer_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                             struct awk_cursor *c) {
    (void) c;
    if (opcode == 0) {
        destroy_with_data(cl, obj);
        return 1;
    }
    return 0;
}

/* ---- wl_surface ----------------------------------------------------------- */
static void frame_cb_free(struct awk_frame_cb *fc) {
    while (fc) {
        struct awk_frame_cb *n = fc->next;
        free(fc);
        fc = n;
    }
}

static void surface_unref_current(struct awk_surface *surf) {
    if (surf->current) {
        buffer_unref(surf->current);
        surf->current = NULL;
    }
}

static void surface_free_data(struct awk_client *cl, struct awk_obj *obj) {
    struct awk_surface *surf = obj->data;
    struct aokwl_server *s = cl->s;
    obj->data = NULL;
    if (!surf) return;
    if (s->kbd_surface == surf) {
        if (s->kbd_client && s->kbd_client->keyboard) {
            awk_ev_begin(s->kbd_client, s->kbd_client->keyboard->id, 2); /* leave */
            awk_ev_u32(s->kbd_client, awk_next_serial(s));
            awk_ev_u32(s->kbd_client, surf->obj->id);
            awk_ev_end(s->kbd_client);
            awk_flush(s->kbd_client);
        }
        s->kbd_surface = NULL;
        s->kbd_client = NULL;
    }
    if (cl->focused == surf) cl->focused = NULL;
    if (cl->pointer_focus == surf) cl->pointer_focus = NULL;
    frame_cb_free(surf->frame_cbs);
    surf->frame_cbs = NULL;
    surface_unref_current(surf);
    free(surf);
}

/* Copy the buffer into the output back buffer at (0,0), clipped to the output,
 * nearest-neighbour scaled if the buffer is smaller than the output. */
static void composite_buffer(struct aokwl_server *s, const struct awk_buffer *b) {
    if (!b || !b->data) return;
    int ow = s->width, oh = s->height;
    const uint32_t *src = (const uint32_t *)b->data;
    int sstride = b->stride / 4;
    uint32_t *dst = s->pixels;
    for (int y = 0; y < oh; y++) {
        int sy = (int)((int64_t)y * b->height / oh);
        if (sy >= b->height) sy = b->height - 1;
        const uint32_t *srow = src + (size_t)sy * (size_t)sstride;
        uint32_t *drow = dst + (size_t)y * (size_t)s->stride;
        if (b->width == ow) {
            memcpy(drow, srow, (size_t)ow * 4);
        } else {
            for (int x = 0; x < ow; x++) {
                int sx = (int)((int64_t)x * b->width / ow);
                if (sx >= b->width) sx = b->width - 1;
                drow[x] = srow[sx];
            }
        }
    }
}

void awk_send_configure(struct awk_client *cl, struct awk_surface *surf) {
    if (!surf || !surf->xdg_surface || !surf->xdg_surface->data) return;
    struct aokwl_server *s = cl->s;
    struct awk_xdg_surface *xdg = surf->xdg_surface->data;
    uint32_t serial = awk_next_serial(s);
    if (xdg->toplevel) {
        awk_ev_begin(cl, xdg->toplevel->id, 0); /* xdg_toplevel.configure */
        awk_ev_i32(cl, s->width);
        awk_ev_i32(cl, s->height);
        awk_ev_array(cl, NULL, 0); /* states: none */
        awk_ev_end(cl);
    }
    xdg->configure_serial = serial;
    xdg->configure_sent = true;
    xdg->acked = false;
    awk_ev_begin(cl, surf->xdg_surface->id, 0); /* xdg_surface.configure */
    awk_ev_u32(cl, serial);
    awk_ev_end(cl);
    awk_flush(cl);
}

void awk_focus_surface(struct awk_client *cl, struct awk_surface *surf) {
    struct aokwl_server *s = cl->s;
    if (!surf) return;
    if (s->kbd_client == cl && s->kbd_surface == surf && cl->focused == surf) return;
    if (s->kbd_client && s->kbd_surface && s->kbd_client->keyboard) {
        struct awk_client *old = s->kbd_client;
        awk_ev_begin(old, old->keyboard->id, 2); /* wl_keyboard.leave */
        awk_ev_u32(old, awk_next_serial(s));
        awk_ev_u32(old, s->kbd_surface->obj->id);
        awk_ev_end(old);
        awk_flush(old);
        if (old->focused == s->kbd_surface) old->focused = NULL;
    }
    s->kbd_client = cl;
    s->kbd_surface = surf;
    cl->focused = surf;
    if (cl->keyboard) {
        awk_ev_begin(cl, cl->keyboard->id, 1); /* wl_keyboard.enter */
        awk_ev_u32(cl, awk_next_serial(s));
        awk_ev_u32(cl, surf->obj->id);
        awk_ev_array(cl, NULL, 0); /* keys pressed: none */
        awk_ev_end(cl);
        awk_ev_begin(cl, cl->keyboard->id, 4); /* modifiers */
        awk_ev_u32(cl, awk_next_serial(s));
        awk_ev_u32(cl, s->mods_depressed);
        awk_ev_u32(cl, s->mods_latched);
        awk_ev_u32(cl, s->mods_locked);
        awk_ev_u32(cl, s->mods_group);
        awk_ev_end(cl);
        awk_flush(cl);
    }
}

static void surface_unmap(struct awk_surface *surf) {
    struct aokwl_server *s = surf->cl->s;
    if (s->kbd_surface == surf) {
        if (s->kbd_client && s->kbd_client->keyboard) {
            awk_ev_begin(s->kbd_client, s->kbd_client->keyboard->id, 2);
            awk_ev_u32(s->kbd_client, awk_next_serial(s));
            awk_ev_u32(s->kbd_client, surf->obj->id);
            awk_ev_end(s->kbd_client);
            awk_flush(s->kbd_client);
        }
        s->kbd_surface = NULL;
        s->kbd_client = NULL;
    }
    if (surf->cl->focused == surf) surf->cl->focused = NULL;
    surf->mapped = false;
    surface_unref_current(surf);
}

static void surface_commit(struct awk_client *cl, struct awk_surface *surf) {
    struct aokwl_server *s = cl->s;
    if (surf->xdg_surface && surf->xdg_surface->data) {
        struct awk_xdg_surface *xdg = surf->xdg_surface->data;
        if (!xdg->configure_sent) awk_send_configure(cl, surf);
    }
    if (!surf->attach_pending) {
        /* commit without a new buffer: frame callbacks still fire when mapped */
        if (surf->mapped && surf->frame_cbs) {
            uint32_t t = awk_now_ms();
            struct awk_frame_cb *fc = surf->frame_cbs;
            surf->frame_cbs = NULL;
            while (fc) {
                struct awk_frame_cb *n = fc->next;
                awk_ev_begin(cl, fc->obj->id, 0); /* wl_callback.done */
                awk_ev_u32(cl, t);
                awk_ev_end(cl);
                awk_destroy_obj(cl, fc->obj);
                free(fc);
                fc = n;
            }
        }
        return;
    }
    surf->attach_pending = false;
    struct awk_obj *bo = surf->pending_buffer_id ? awk_obj_find(cl, surf->pending_buffer_id) : NULL;
    struct awk_buffer *nb = (bo && bo->iface == &awk_wl_buffer_iface) ? bo->data : NULL;
    if (!nb) {
        /* attach(NULL): unmap */
        if (surf->mapped) surface_unmap(surf);
        surf->pending_buffer_id = 0;
        return;
    }
    if (surf->current != nb) {
        surface_unref_current(surf);
        nb->refs++;
        surf->current = nb;
    }
    composite_buffer(s, nb);
    s->dirty = true;
    /* wl_buffer.release: we copied the pixels, the client may draw again */
    if (nb->obj) {
        awk_ev_begin(cl, nb->obj->id, 0); /* wl_buffer.release */
        awk_ev_end(cl);
        nb->released = true;
    }
    surf->mapped = true;
    if (surf->xdg_surface && surf->xdg_surface->data) {
        struct awk_xdg_surface *xdg = surf->xdg_surface->data;
        if (xdg->toplevel) awk_focus_surface(cl, surf);
    }
    /* frame callbacks: the frame is presented at the end of this step */
    if (surf->frame_cbs) {
        uint32_t t = awk_now_ms();
        struct awk_frame_cb *fc = surf->frame_cbs;
        surf->frame_cbs = NULL;
        while (fc) {
            struct awk_frame_cb *n = fc->next;
            awk_ev_begin(cl, fc->obj->id, 0); /* wl_callback.done */
            awk_ev_u32(cl, t);
            awk_ev_end(cl);
            awk_destroy_obj(cl, fc->obj);
            free(fc);
            fc = n;
        }
    }
    awk_flush(cl);
}

static int wl_surface_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                              struct awk_cursor *c) {
    struct awk_surface *surf = obj->data;
    switch (opcode) {
    case 0: /* destroy */
        destroy_with_data(cl, obj);
        return 1;
    case 1: { /* attach(object buffer, int x, int y) */
        uint32_t buf = awk_rd_obj(c);
        int32_t x = awk_rd_i32(c);
        int32_t y = awk_rd_i32(c);
        if (surf) {
            surf->pending_buffer_id = buf;
            surf->attach_pending = true;
            surf->attach_x = x;
            surf->attach_y = y;
        }
        return 0;
    }
    case 2: /* damage(x, y, w, h) */
        return 0;
    case 3: { /* frame(new_id callback) */
        uint32_t cb = awk_rd_obj(c);
        struct awk_obj *o = new_obj(cl, cb, &awk_wl_callback_iface, NULL, 1);
        if (o && surf) {
            struct awk_frame_cb *fc = calloc(1, sizeof(*fc));
            if (fc) {
                fc->obj = o;
                fc->next = surf->frame_cbs;
                surf->frame_cbs = fc;
            }
        }
        return 0;
    }
    case 4: /* set_opaque_region(object region) */
    case 5: /* set_input_region(object region) */
    case 7: /* set_buffer_transform(int) */
    case 9: /* damage_buffer(x, y, w, h) */
    case 10: /* offset(x, y) */
        return 0;
    case 6: /* commit */
        if (surf) surface_commit(cl, surf);
        return 0;
    case 8: { /* set_buffer_scale(int) */
        int32_t sc = awk_rd_i32(c);
        if (surf && sc > 0) surf->scale = sc;
        return 0;
    }
    default:
        return 0;
    }
}

/* ---- wl_output ------------------------------------------------------------ */
static int wl_output_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                             struct awk_cursor *c) {
    (void) c;
    if (opcode == 0) { /* release (since 3) */
        destroy_with_data(cl, obj);
        return 1;
    }
    return 0;
}

/* ---- wl_seat / wl_pointer / wl_keyboard ----------------------------------- */
const char *aokwl_server_keymap(size_t *length) {
    if (length) *length = (size_t)(aokwl_keymap_us_size - 1);
    return aokwl_keymap_us;
}

static void send_keymap(struct awk_client *cl, struct awk_obj *kbd) {
#ifdef AOKWL_TEST_HOOKS
    /* sandbox kernels without SCM_RIGHTS: the fd would be dropped and the
     * client would treat the message as a protocol error */
    if (getenv("AOKWL_TEST_NO_FD")) return;
#endif
    const char *tmpdir = getenv("TMPDIR");
    char path[256];
    if (!tmpdir || !*tmpdir) tmpdir = "/tmp";
    snprintf(path, sizeof(path), "%s/aokwl-keymap-XXXXXX", tmpdir);
    int fd = mkstemp(path);
    if (fd < 0) return;
    unlink(path);
    const char *km = aokwl_keymap_us;
    size_t total = aokwl_keymap_us_size - 1; /* without the C string's NUL */
    size_t off = 0;
    while (off < total) {
        ssize_t n = write(fd, km + off, total - off);
        if (n <= 0) break;
        off += (size_t)n;
    }
    if (off != total) {
        close(fd);
        return;
    }
    (void) lseek(fd, 0, SEEK_SET);
    awk_ev_begin(cl, kbd->id, 0); /* wl_keyboard.keymap */
    awk_ev_u32(cl, 1);            /* format: xkb_v1 */
    awk_ev_u32(cl, (uint32_t)total);
    awk_ev_end_fd(cl, fd);
}

static int wl_seat_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                           struct awk_cursor *c) {
    switch (opcode) {
    case 0: { /* get_pointer(new_id id) */
        uint32_t id = awk_rd_obj(c);
        struct awk_obj *o = new_obj(cl, id, &awk_wl_pointer_iface, NULL, obj->version);
        if (o) cl->pointer = o;
        return 0;
    }
    case 1: { /* get_keyboard(new_id id) */
        uint32_t id = awk_rd_obj(c);
        struct awk_obj *o = new_obj(cl, id, &awk_wl_keyboard_iface, NULL, obj->version);
        if (!o) return 0;
        cl->keyboard = o;
        send_keymap(cl, o);
        if (obj->version >= 4) {
            awk_ev_begin(cl, id, 5); /* repeat_info */
            awk_ev_i32(cl, 25);
            awk_ev_i32(cl, 400);
            awk_ev_end(cl);
        }
        if (cl->focused) {
            struct aokwl_server *s = cl->s;
            awk_ev_begin(cl, id, 1); /* enter */
            awk_ev_u32(cl, awk_next_serial(s));
            awk_ev_u32(cl, cl->focused->obj->id);
            awk_ev_array(cl, NULL, 0);
            awk_ev_end(cl);
            awk_ev_begin(cl, id, 4); /* modifiers */
            awk_ev_u32(cl, awk_next_serial(s));
            awk_ev_u32(cl, s->mods_depressed);
            awk_ev_u32(cl, s->mods_latched);
            awk_ev_u32(cl, s->mods_locked);
            awk_ev_u32(cl, s->mods_group);
            awk_ev_end(cl);
        }
        awk_flush(cl);
        return 0;
    }
    case 2: { /* get_touch(new_id id) */
        uint32_t id = awk_rd_obj(c);
        struct awk_obj *o = new_obj(cl, id, &awk_wl_touch_iface, NULL, obj->version);
        if (o) cl->touch = o;
        return 0;
    }
    case 3: /* release (since 5) */
        destroy_with_data(cl, obj);
        return 1;
    default:
        return 0;
    }
}

static int wl_pointer_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                              struct awk_cursor *c) {
    (void) c;
    if (opcode == 1) { /* release */
        if (cl->pointer == obj) {
            cl->pointer = NULL;
            cl->pointer_focus = NULL;
        }
        destroy_with_data(cl, obj);
        return 1;
    }
    return 0; /* set_cursor: accepted and ignored */
}

static int wl_keyboard_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c) {
    (void) c;
    if (opcode == 0) { /* release */
        if (cl->keyboard == obj) cl->keyboard = NULL;
        destroy_with_data(cl, obj);
        return 1;
    }
    return 0;
}

static int wl_touch_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                            struct awk_cursor *c) {
    (void) c;
    if (opcode == 0) { /* release */
        if (cl->touch == obj) cl->touch = NULL;
        destroy_with_data(cl, obj);
        return 1;
    }
    return 0;
}

/* ---- xdg-shell ------------------------------------------------------------ */
static int xdg_wm_base_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c) {
    switch (opcode) {
    case 0: /* destroy */
        destroy_with_data(cl, obj);
        return 1;
    case 1: { /* create_positioner(new_id id) */
        uint32_t id = awk_rd_obj(c);
        new_obj(cl, id, &awk_xdg_positioner_iface, NULL, obj->version);
        return 0;
    }
    case 2: { /* get_xdg_surface(new_id id, object surface) */
        uint32_t id = awk_rd_obj(c);
        uint32_t sid = awk_rd_obj(c);
        struct awk_obj *so = awk_obj_find(cl, sid);
        if (!so || so->iface != &awk_wl_surface_iface || !so->data) {
            awk_display_error(cl, obj->id, 1, "xdg_wm_base: surface is not a wl_surface");
            return 0;
        }
        struct awk_xdg_surface *xdg = calloc(1, sizeof(*xdg));
        if (!xdg) return 0;
        xdg->surface = so->data;
        struct awk_obj *o = new_obj(cl, id, &awk_xdg_surface_iface, xdg, obj->version);
        if (!o) {
            free(xdg);
            return 0;
        }
        xdg->obj = o;
        xdg->surface->xdg_surface = o;
        return 0;
    }
    case 3: /* pong(serial) */
        return 0;
    default:
        return 0;
    }
}

static void xdg_positioner_free_data(struct awk_client *cl, struct awk_obj *obj) {
    (void) cl;
    obj->data = NULL;
}

static int xdg_positioner_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                  struct awk_cursor *c) {
    (void) c;
    (void) cl;
    if (opcode == 0) {
        destroy_with_data(cl, obj);
        return 1;
    }
    return 0;
}

static void xdg_surface_free_data(struct awk_client *cl, struct awk_obj *obj) {
    (void) cl;
    struct awk_xdg_surface *xdg = obj->data;
    obj->data = NULL;
    if (!xdg) return;
    if (xdg->surface) {
        if (xdg->surface->xdg_surface == obj) xdg->surface->xdg_surface = NULL;
        xdg->surface = NULL;
    }
    free(xdg);
}

static int xdg_surface_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c) {
    struct awk_xdg_surface *xdg = obj->data;
    switch (opcode) {
    case 0: /* destroy */
        destroy_with_data(cl, obj);
        return 1;
    case 1: { /* get_toplevel(new_id id) */
        uint32_t id = awk_rd_obj(c);
        if (!xdg) return 0;
        struct awk_toplevel *tl = calloc(1, sizeof(*tl));
        if (!tl) return 0;
        tl->xdg = xdg;
        struct awk_obj *o = new_obj(cl, id, &awk_xdg_toplevel_iface, tl, obj->version);
        if (!o) {
            free(tl);
            return 0;
        }
        tl->obj = o;
        xdg->toplevel = o;
        if (xdg->surface) xdg->surface->toplevel = o;
        return 0;
    }
    case 2: { /* get_popup(new_id id, object parent, object positioner) */
        uint32_t id = awk_rd_obj(c);
        new_obj(cl, id, &awk_xdg_popup_iface, NULL, obj->version);
        return 0;
    }
    case 3: /* set_window_geometry(x, y, w, h) */
        return 0;
    case 4: /* ack_configure(serial) */
        if (xdg) xdg->acked = true;
        return 0;
    default:
        return 0;
    }
}

static void xdg_toplevel_free_data(struct awk_client *cl, struct awk_obj *obj) {
    (void) cl;
    struct awk_toplevel *tl = obj->data;
    obj->data = NULL;
    if (!tl) return;
    if (tl->xdg) {
        if (tl->xdg->toplevel == obj) tl->xdg->toplevel = NULL;
        if (tl->xdg->surface && tl->xdg->surface->toplevel == obj) tl->xdg->surface->toplevel = NULL;
        tl->xdg = NULL;
    }
    free(tl->title);
    free(tl->app_id);
    free(tl);
}

static int xdg_toplevel_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                struct awk_cursor *c) {
    struct awk_toplevel *tl = obj->data;
    switch (opcode) {
    case 0: /* destroy */
        destroy_with_data(cl, obj);
        return 1;
    case 1: /* set_parent(object parent) */
    case 4: /* show_window_menu */
    case 5: /* move */
    case 6: /* resize */
    case 7: /* set_max_size */
    case 8: /* set_min_size */
    case 11: /* set_fullscreen */
        return 0;
    case 2: { /* set_title(string) */
        char buf[256];
        awk_rd_str(c, buf, sizeof(buf));
        if (tl) {
            free(tl->title);
            tl->title = strdup(buf);
        }
        return 0;
    }
    case 3: { /* set_app_id(string) */
        char buf[256];
        awk_rd_str(c, buf, sizeof(buf));
        if (tl) {
            free(tl->app_id);
            tl->app_id = strdup(buf);
        }
        return 0;
    }
    case 9: /* set_maximized */
    case 10: /* unset_maximized */
    case 12: /* unset_fullscreen */
    case 13: /* set_minimized */
        return 0;
    default:
        return 0;
    }
}

static int xdg_popup_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                             struct awk_cursor *c) {
    (void) c;
    if (opcode == 0) {
        destroy_with_data(cl, obj);
        return 1;
    }
    return 0;
}

/* ---- interface tables ----------------------------------------------------- */
const struct awk_iface awk_wl_display_iface = {"wl_display", 1, wl_display_request, NULL};
const struct awk_iface awk_wl_registry_iface = {"wl_registry", 1, wl_registry_request, NULL};
const struct awk_iface awk_wl_callback_iface = {"wl_callback", 1, wl_callback_request, NULL};
const struct awk_iface awk_wl_compositor_iface = {"wl_compositor", 4, wl_compositor_request, NULL};
const struct awk_iface awk_wl_region_iface = {"wl_region", 1, wl_region_request, NULL};
const struct awk_iface awk_wl_surface_iface = {"wl_surface", 6, wl_surface_request, surface_free_data};
const struct awk_iface awk_wl_shm_iface = {"wl_shm", 1, wl_shm_request, NULL};
const struct awk_iface awk_wl_shm_pool_iface = {"wl_shm_pool", 2, wl_shm_pool_request, pool_free_data};
const struct awk_iface awk_wl_buffer_iface = {"wl_buffer", 1, wl_buffer_request, buffer_free_data};
const struct awk_iface awk_wl_output_iface = {"wl_output", 4, wl_output_request, NULL};
const struct awk_iface awk_wl_seat_iface = {"wl_seat", 5, wl_seat_request, NULL};
const struct awk_iface awk_wl_pointer_iface = {"wl_pointer", 5, wl_pointer_request, NULL};
const struct awk_iface awk_wl_keyboard_iface = {"wl_keyboard", 5, wl_keyboard_request, NULL};
const struct awk_iface awk_wl_touch_iface = {"wl_touch", 5, wl_touch_request, NULL};
const struct awk_iface awk_xdg_wm_base_iface = {"xdg_wm_base", 2, xdg_wm_base_request, NULL};
const struct awk_iface awk_xdg_positioner_iface = {"xdg_positioner", 2, xdg_positioner_request, xdg_positioner_free_data};
const struct awk_iface awk_xdg_surface_iface = {"xdg_surface", 2, xdg_surface_request, xdg_surface_free_data};
const struct awk_iface awk_xdg_toplevel_iface = {"xdg_toplevel", 2, xdg_toplevel_request, xdg_toplevel_free_data};
const struct awk_iface awk_xdg_popup_iface = {"xdg_popup", 2, xdg_popup_request, NULL};
