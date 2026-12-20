/* data_device.c — wl_data_device_manager: clipboard offers, selections and the host clipboard source. */
#define _POSIX_C_SOURCE 200809L
#include "aokwl_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* helpers from protocol.c */
struct awk_obj *awk_new_obj(struct awk_client *cl, uint32_t id, const struct awk_iface *iface,
                            void *data, uint32_t version);
void awk_destroy_with_data(struct awk_client *cl, struct awk_obj *obj);

/* ---- wl_data_device_manager (clipboard) ----------------------------------- */
static uint32_t server_new_id(struct aokwl_server *s, struct awk_client *cl) {
    for (int i = 0; i < 0x100000; i++) {
        uint32_t id = 0xff000000u | (s->server_id_counter & 0xffffffu);
        s->server_id_counter++;
        if (!awk_obj_find(cl, id)) return id;
    }
    return 0;
}

static struct awk_obj *new_server_obj(struct awk_client *cl, const struct awk_iface *iface, void *data) {
    uint32_t id = server_new_id(cl->s, cl);
    if (!id) return NULL;
    struct awk_obj *o = awk_obj_add(cl, id, iface, data);
    if (o) o->version = (uint32_t)iface->version;
    return o;
}

static void send_cancelled(struct awk_data_source *src) {
    if (!src || !src->cl || !src->obj) return;
    struct awk_client *cl = src->cl;
    awk_ev_begin(cl, src->obj->id, 2); /* wl_data_source.cancelled */
    awk_ev_end(cl);
    awk_flush(cl);
}

/* forward declarations of the drag-and-drop helpers (below) */
static void dnd_reset(struct aokwl_server *s);
static void dnd_abort(struct aokwl_server *s, bool cancel_source);
static void dnd_complete(struct aokwl_server *s);
void data_offer_free_data(struct awk_client *cl, struct awk_obj *obj) {
    struct awk_data_offer *of = obj->data;
    obj->data = NULL;
    struct aokwl_server *s = cl ? cl->s : NULL;
    if (s && s->dnd.offer_obj == obj) {
        /* the target destroyed the drag offer: the drag is over */
        s->dnd.offer_obj = NULL;
        if (s->dnd.active) dnd_abort(s, true);
    }
    if (!of) return;
    if (of->device && of->device->offer == obj) of->device->offer = NULL;
    free(of);
}

void data_source_free_data(struct awk_client *cl, struct awk_obj *obj) {
    struct awk_data_source *src = obj->data;
    obj->data = NULL;
    if (!src) return;
    struct aokwl_server *s = cl ? cl->s : NULL;
    if (s && s->dnd.active && s->dnd.source == src) {
        s->dnd.source = NULL;   /* dnd_abort must not touch the freed source */
        s->dnd.source_cl = NULL;
        dnd_abort(s, false);
    }
    if (s && s->selection == src) awk_selection_owner_gone(s, src);
    free(src);
}

void data_device_free_data(struct awk_client *cl, struct awk_obj *obj) {
    struct awk_data_device *dev = obj->data;
    obj->data = NULL;
    if (!dev) return;
    struct aokwl_server *s = cl ? cl->s : NULL;
    if (s) {
        if (s->dnd.active && s->dnd.target_dev == dev) {
            s->dnd.target_dev = NULL;
            s->dnd.target_cl = NULL;
            dnd_abort(s, true);
        }
        struct awk_data_device **pp = &s->data_devices;
        while (*pp && *pp != dev) pp = &(*pp)->next;
        if (*pp) *pp = dev->next;
    }
    free(dev);
}

/* ---- drag and drop -------------------------------------------------------- */
static void dnd_reset(struct aokwl_server *s) {
    memset(&s->dnd, 0, sizeof(s->dnd));
}

/* End a drag that did not finish with a drop+finish: tell the source it was
 * cancelled (when asked), leave the target's surface and drop the offer. */
static void dnd_abort(struct aokwl_server *s, bool cancel_source) {
    if (!s->dnd.active && !s->dnd.offer_obj) {
        dnd_reset(s);
        return;
    }
    struct awk_client *src_cl = s->dnd.source_cl;
    struct awk_data_source *src = s->dnd.source;
    struct awk_client *tgt_cl = s->dnd.target_cl;
    struct awk_data_device *tgt_dev = s->dnd.target_dev;
    struct awk_obj *offer = s->dnd.offer_obj;
    s->dnd.active = false;
    s->dnd.offer_obj = NULL;
    if (cancel_source && src_cl && src && src->obj && !src_cl->dead) {
        awk_ev_begin(src_cl, src->obj->id, 2); /* wl_data_source.cancelled */
        awk_ev_end(src_cl);
        awk_flush(src_cl);
    }
    if (tgt_cl && tgt_dev && !tgt_cl->dead && tgt_dev->obj) {
        awk_ev_begin(tgt_cl, tgt_dev->obj->id, 2); /* wl_data_device.leave */
        awk_ev_end(tgt_cl);
        awk_flush(tgt_cl);
    }
    if (offer && tgt_cl && !tgt_cl->dead) awk_destroy_with_data(tgt_cl, offer);
    dnd_reset(s);
}

/* The target sent wl_data_offer.finish: the drag succeeded. */
static void dnd_complete(struct aokwl_server *s) {
    struct awk_client *src_cl = s->dnd.source_cl;
    struct awk_data_source *src = s->dnd.source;
    struct awk_client *tgt_cl = s->dnd.target_cl;
    struct awk_data_device *tgt_dev = s->dnd.target_dev;
    struct awk_obj *offer = s->dnd.offer_obj;
    uint32_t action = s->dnd.action;
    s->dnd.active = false;
    s->dnd.offer_obj = NULL;
    if (src_cl && src && src->obj && !src_cl->dead) {
        awk_ev_begin(src_cl, src->obj->id, 5); /* wl_data_source.action */
        awk_ev_u32(src_cl, action);
        awk_ev_end(src_cl);
        awk_ev_begin(src_cl, src->obj->id, 4); /* wl_data_source.dnd_finished */
        awk_ev_end(src_cl);
        awk_flush(src_cl);
    }
    if (tgt_cl && tgt_dev && !tgt_cl->dead && tgt_dev->obj) {
        awk_ev_begin(tgt_cl, tgt_dev->obj->id, 2); /* wl_data_device.leave */
        awk_ev_end(tgt_cl);
        awk_flush(tgt_cl);
    }
    if (offer && tgt_cl && !tgt_cl->dead) awk_destroy_with_data(tgt_cl, offer);
    dnd_reset(s);
}

/* The surface the pointer is over (a mapped toplevel), and its client. */
static struct awk_surface *dnd_target_surface(struct aokwl_server *s, struct awk_client **owner) {
    for (struct awk_client *c = s->clients; c; c = c->next) {
        for (size_t i = 0; i < c->objs.cap; i++) {
            struct awk_obj *o = c->objs.slots[i];
            if (!o || o == (struct awk_obj *)(uintptr_t)1) continue;
            if (o->iface == &awk_xdg_toplevel_iface && o->data) {
                struct awk_toplevel *tl = o->data;
                if (tl->xdg && tl->xdg->surface && tl->xdg->surface->mapped) {
                    *owner = c;
                    return tl->xdg->surface;
                }
            }
        }
    }
    return NULL;
}

static struct awk_data_device *first_device_of(struct aokwl_server *s, struct awk_client *cl) {
    for (struct awk_data_device *dev = s->data_devices; dev; dev = dev->next) {
        if (dev->cl == cl) return dev;
    }
    return NULL;
}

void awk_dnd_pointer_motion(struct aokwl_server *s, double x, double y) {
    if (!s || !s->dnd.active || s->dnd.dropped) return;
    struct awk_client *cl = s->dnd.target_cl;
    struct awk_data_device *dev = s->dnd.target_dev;
    if (!cl || !dev || cl->dead) return;
    awk_ev_begin(cl, dev->obj->id, 3); /* wl_data_device.motion */
    awk_ev_u32(cl, awk_now_ms());
    awk_ev_fixed(cl, (int32_t)(x * 256.0));
    awk_ev_fixed(cl, (int32_t)(y * 256.0));
    awk_ev_end(cl);
    awk_flush(cl);
}

void awk_dnd_pointer_button(struct aokwl_server *s, int pressed) {
    if (!s || !s->dnd.active || s->dnd.dropped) return;
    if (pressed) return; /* the drop happens when the dragging button is released */
    struct awk_client *tgt = s->dnd.target_cl;
    struct awk_data_device *dev = s->dnd.target_dev;
    struct awk_client *src_cl = s->dnd.source_cl;
    struct awk_data_source *src = s->dnd.source;
    s->dnd.dropped = true;
    if (tgt && dev && !tgt->dead) {
        awk_ev_begin(tgt, dev->obj->id, 4); /* wl_data_device.drop */
        awk_ev_end(tgt);
        awk_flush(tgt);
    }
    if (src_cl && src && src->obj && !src_cl->dead) {
        awk_ev_begin(src_cl, src->obj->id, 3); /* wl_data_source.dnd_drop_performed */
        awk_ev_end(src_cl);
        awk_flush(src_cl);
    }
}

/* Send the current selection to every data device: drop the old offer, make a
 * new wl_data_offer with one offer(mime) per type, then selection(offer). The
 * owner of a client source gets selection(NULL) instead (no self-offer); the
 * host source is offered to every client. */
/* Send the current selection (or NULL) to one data device. */
static void selection_offer_to_device(struct aokwl_server *s, struct awk_data_device *dev,
                                      struct awk_data_source *src) {
    struct awk_client *cl = dev->cl;
    if (dev->offer) {
        struct awk_obj *old = dev->offer;
        struct awk_data_offer *oof = old->data;
        if (oof) oof->device = NULL;
        dev->offer = NULL;
        awk_destroy_with_data(cl, old); /* delete_id for the old offer */
    }
    if (!src || (src != &s->server_clip && src->cl == cl)) {
        awk_ev_begin(cl, dev->obj->id, 5); /* wl_data_device.selection(NULL) */
        awk_ev_u32(cl, 0);
        awk_ev_end(cl);
        awk_flush(cl);
        return;
    }
    struct awk_data_offer *of = calloc(1, sizeof(*of));
    if (!of) return;
    of->cl = cl;
    of->source = src;
    of->device = dev;
    struct awk_obj *oobj = new_server_obj(cl, &awk_wl_data_offer_iface, of);
    if (!oobj) {
        free(of);
        return;
    }
    of->obj = oobj;
    dev->offer = oobj;
    awk_ev_begin(cl, dev->obj->id, 0); /* wl_data_device.data_offer(new_id) */
    awk_ev_u32(cl, oobj->id);
    awk_ev_end(cl);
    for (int i = 0; i < src->nmimes; i++) {
        awk_ev_begin(cl, oobj->id, 0); /* wl_data_offer.offer(mime) */
        awk_ev_str(cl, src->mimes[i]);
        awk_ev_end(cl);
    }
    awk_ev_begin(cl, dev->obj->id, 5); /* wl_data_device.selection(offer) */
    awk_ev_u32(cl, oobj->id);
    awk_ev_end(cl);
    awk_flush(cl);
}

void awk_selection_broadcast(struct aokwl_server *s) {
    for (struct awk_data_device *dev = s->data_devices; dev; dev = dev->next) {
        if (dev->cl->dead) continue;
        selection_offer_to_device(s, dev, s->selection);
    }
}

void awk_selection_owner_gone(struct aokwl_server *s, struct awk_data_source *src) {
    if (s->selection == src) {
        /* the source struct is about to be freed: do not broadcast now (this
         * can run inside client teardown); step() does it after the dead
         * clients are gone */
        s->selection = NULL;
        s->selection_dirty = true;
    }
}

int wl_data_device_manager_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                          struct awk_cursor *c) {
    switch (opcode) {
    case 0: { /* create_data_source(new_id id) */
        uint32_t id = awk_rd_obj(c);
        struct awk_data_source *src = calloc(1, sizeof(*src));
        if (!src) return 0;
        src->cl = cl;
        struct awk_obj *o = awk_new_obj(cl, id, &awk_wl_data_source_iface, src, obj->version);
        if (!o) {
            free(src);
            return 0;
        }
        src->obj = o;
        return 0;
    }
    case 1: { /* get_data_device(new_id id, object seat) */
        uint32_t id = awk_rd_obj(c);
        (void)awk_rd_obj(c); /* seat */
        struct awk_data_device *dev = calloc(1, sizeof(*dev));
        if (!dev) return 0;
        dev->cl = cl;
        struct awk_obj *o = awk_new_obj(cl, id, &awk_wl_data_device_iface, dev, obj->version);
        if (!o) {
            free(dev);
            return 0;
        }
        dev->obj = o;
        struct aokwl_server *s = cl->s;
        dev->next = s->data_devices;
        s->data_devices = dev;
        /* a new data device learns the current selection straight away */
        if (s->selection && !(s->selection != &s->server_clip && s->selection->cl == cl))
            selection_offer_to_device(s, dev, s->selection);
        return 0;
    }
    default:
        return 0;
    }
}

int wl_data_source_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                  struct awk_cursor *c) {
    struct awk_data_source *src = obj->data;
    switch (opcode) {
    case 0: { /* offer(string mime_type) */
        char mime[AWK_MIME_LEN];
        awk_rd_str(c, mime, sizeof(mime));
        if (src && mime[0] && src->nmimes < AWK_MAX_MIMES) {
            snprintf(src->mimes[src->nmimes], AWK_MIME_LEN, "%s", mime);
            src->nmimes++;
        }
        return 0;
    }
    case 1: /* destroy */
        awk_destroy_with_data(cl, obj);
        return 1;
    case 2: { /* set_actions(uint dnd_actions) */
        uint32_t actions = awk_rd_u32(c);
        (void)awk_rd_u32(c); /* preferred_action */
        if (!src) return 0;
        src->dnd_actions = actions;
        struct aokwl_server *s = cl->s;
        if (s && s->dnd.active && s->dnd.source == src && s->dnd.offer_obj && s->dnd.target_cl &&
            !s->dnd.target_cl->dead) {
            awk_ev_begin(s->dnd.target_cl, s->dnd.offer_obj->id, 1); /* wl_data_offer.source_actions */
            awk_ev_u32(s->dnd.target_cl, actions);
            awk_ev_end(s->dnd.target_cl);
            awk_flush(s->dnd.target_cl);
        }
        return 0;
    }
    default:
        return 0;
    }
}

int wl_data_device_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                  struct awk_cursor *c) {
    struct aokwl_server *s = cl->s;
    switch (opcode) {
    case 0: { /* start_drag(source?, origin, icon?, serial) */
        uint32_t srcid = awk_rd_obj(c);
        (void)awk_rd_obj(c); /* origin surface */
        (void)awk_rd_obj(c); /* icon surface (not drawn) */
        uint32_t serial = awk_rd_u32(c);
        if (s->dnd.active || s->dnd.offer_obj) dnd_abort(s, true);
        if (srcid == 0) return 0; /* no source: the drag would carry nothing */
        struct awk_obj *so = awk_obj_find(cl, srcid);
        if (!so || so->iface != &awk_wl_data_source_iface || !so->data) {
            awk_display_error(cl, obj->id, 1, "wl_data_device: drag source is not a wl_data_source");
            return 0;
        }
        struct awk_data_source *src = so->data;
        struct awk_client *owner = NULL;
        struct awk_surface *ts = dnd_target_surface(s, &owner);
        if (!ts || !owner || owner->dead) return 0;
        struct awk_data_device *dev = first_device_of(s, owner);
        if (!dev) return 0;
        struct awk_data_offer *of = calloc(1, sizeof(*of));
        if (!of) return 0;
        of->cl = owner;
        of->source = src;
        of->device = NULL; /* a drag offer is not the device's selection offer */
        struct awk_obj *oobj = new_server_obj(owner, &awk_wl_data_offer_iface, of);
        if (!oobj) {
            free(of);
            return 0;
        }
        of->obj = oobj;
        s->dnd.active = true;
        s->dnd.source_cl = cl;
        s->dnd.source = src;
        s->dnd.offer_obj = oobj;
        s->dnd.target_cl = owner;
        s->dnd.target_dev = dev;
        s->dnd.serial = serial;
        double px = s->pointer_valid ? s->pointer_x : 0.0;
        double py = s->pointer_valid ? s->pointer_y : 0.0;
        awk_ev_begin(owner, dev->obj->id, 0); /* wl_data_device.data_offer(new_id) */
        awk_ev_u32(owner, oobj->id);
        awk_ev_end(owner);
        for (int i = 0; i < src->nmimes; i++) {
            awk_ev_begin(owner, oobj->id, 0); /* wl_data_offer.offer(mime) */
            awk_ev_str(owner, src->mimes[i]);
            awk_ev_end(owner);
        }
        awk_ev_begin(owner, dev->obj->id, 1); /* wl_data_device.enter */
        awk_ev_u32(owner, serial);
        awk_ev_u32(owner, ts->obj->id);
        awk_ev_fixed(owner, (int32_t)(px * 256.0));
        awk_ev_fixed(owner, (int32_t)(py * 256.0));
        awk_ev_u32(owner, oobj->id);
        awk_ev_end(owner);
        if (src->dnd_actions) {
            awk_ev_begin(owner, oobj->id, 1); /* wl_data_offer.source_actions */
            awk_ev_u32(owner, src->dnd_actions);
            awk_ev_end(owner);
        }
        awk_flush(owner);
        return 0;
    }
    case 1: { /* set_selection(source?, serial) */
        uint32_t srcid = awk_rd_obj(c);
        (void)awk_rd_u32(c); /* serial */
        struct awk_data_source *src = NULL;
        if (srcid) {
            struct awk_obj *so = awk_obj_find(cl, srcid);
            if (!so || so->iface != &awk_wl_data_source_iface) {
                awk_display_error(cl, obj->id, 1, "wl_data_device: source is not a wl_data_source");
                return 0;
            }
            src = so->data;
        }
        struct awk_data_source *old = s->selection;
        if (old && old != src && old != &s->server_clip) send_cancelled(old);
        s->selection = src;
        s->clip_serial++;
        if (src != &s->server_clip) {
            /* the cached text was the host's or a previous client's selection */
            free(s->clip_data);
            s->clip_data = NULL;
            s->clip_len = 0;
        }
        awk_selection_broadcast(s);
        return 0;
    }
    case 2: /* release (since 2) */
        awk_destroy_with_data(cl, obj);
        return 1;
    default:
        return 0;
    }
}

static void write_all_fd(int fd, const char *data, size_t len) {
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, data + off, len - off);
        if (n < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (n == 0) break;
        off += (size_t)n;
    }
}

int wl_data_offer_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                 struct awk_cursor *c) {
    struct aokwl_server *s = cl->s;
    struct awk_data_offer *of = obj->data;
    switch (opcode) {
    case 0: { /* accept(serial, mime?) */
        (void)awk_rd_u32(c); /* serial */
        char mime[AWK_MIME_LEN];
        awk_rd_str(c, mime, sizeof(mime));
        if (s && s->dnd.active && obj == s->dnd.offer_obj) s->dnd.accepted = true;
        return 0;
    }
    case 1: { /* receive(string mime_type, fd fd) */
        char mime[AWK_MIME_LEN];
        awk_rd_str(c, mime, sizeof(mime));
        int fd = awk_rd_fd(c);
        if (fd < 0) return 0;
        struct awk_data_source *src = of ? of->source : NULL;
        if (!src) {
            close(fd);
            return 0;
        }
        if (src == &s->server_clip) {
            write_all_fd(fd, s->clip_data ? s->clip_data : "", s->clip_len);
            close(fd);
            return 0;
        }
        if (src->cl && src->obj && !src->cl->dead) {
            /* forward the client's fd to the selection owner as
             * wl_data_source.send(mime, fd) -- the client writes into it */
            awk_ev_begin(src->cl, src->obj->id, 1);
            awk_ev_str(src->cl, mime);
            awk_ev_end_fd(src->cl, fd); /* takes ownership, closes after sending */
            awk_flush(src->cl);
        } else {
            close(fd);
        }
        return 0;
    }
    case 2: /* destroy */
        awk_destroy_with_data(cl, obj);
        return 1;
    case 3: /* finish */
        if (s && s->dnd.active && obj == s->dnd.offer_obj) dnd_complete(s);
        return 0;
    case 4: { /* set_actions(uint dnd_actions, uint preferred_action) */
        uint32_t actions = awk_rd_u32(c);
        uint32_t preferred = awk_rd_u32(c);
        if (!s || !s->dnd.active || obj != s->dnd.offer_obj) return 0;
        uint32_t allowed = actions;
        if (s->dnd.source && s->dnd.source->dnd_actions) allowed &= s->dnd.source->dnd_actions;
        uint32_t chosen = preferred & allowed;
        if (chosen == 0) chosen = allowed ? (allowed & (~allowed + 1)) : 0; /* lowest allowed bit */
        s->dnd.action = chosen;
        if (chosen) {
            awk_ev_begin(cl, obj->id, 2); /* wl_data_offer.action */
            awk_ev_u32(cl, chosen);
            awk_ev_end(cl);
            awk_flush(cl);
            if (s->dnd.source_cl && s->dnd.source && s->dnd.source->obj && !s->dnd.source_cl->dead) {
                awk_ev_begin(s->dnd.source_cl, s->dnd.source->obj->id, 5); /* wl_data_source.action */
                awk_ev_u32(s->dnd.source_cl, chosen);
                awk_ev_end(s->dnd.source_cl);
                awk_flush(s->dnd.source_cl);
            }
        }
        return 0;
    }
    default:
        return 0;
    }
}

/* ---- host clipboard (the server as a data source) ------------------------- */
int aokwl_server_set_clipboard_text(aokwl_server *s, const char *text) {
    if (!s) return -1;
    if (!text) text = "";
    size_t len = strlen(text);
    char *copy = malloc(len + 1);
    if (!copy) return -1;
    memcpy(copy, text, len + 1);
    free(s->clip_data);
    s->clip_data = copy;
    s->clip_len = len;
    s->clip_serial++;
    struct awk_data_source *sc = &s->server_clip;
    if (s->selection && s->selection != sc) send_cancelled(s->selection);
    sc->cl = NULL;
    sc->obj = NULL;
    sc->nmimes = 0;
    snprintf(sc->mimes[sc->nmimes++], AWK_MIME_LEN, "text/plain;charset=utf-8");
    snprintf(sc->mimes[sc->nmimes++], AWK_MIME_LEN, "text/plain");
    snprintf(sc->mimes[sc->nmimes++], AWK_MIME_LEN, "UTF8_STRING");
    s->selection = sc;
    awk_selection_broadcast(s);
    return 0;
}

const char *aokwl_server_get_clipboard_text(aokwl_server *s, size_t *length) {
    if (length) *length = (s && s->clip_data) ? s->clip_len : 0;
    if (!s || !s->clip_data) return NULL;
    return s->clip_data;
}

unsigned aokwl_server_clipboard_serial(const aokwl_server *s) {
    return s ? s->clip_serial : 0;
}

int aokwl_server_fetch_clipboard(aokwl_server *s) {
    if (!s) return -1;
    if (s->clip_pipe_fd >= 0) return -1;
    struct awk_data_source *src = s->selection;
    if (!src) return -1;
    if (src == &s->server_clip) {
        s->clip_serial++;
        return 0;
    }
    if (!src->cl || !src->obj) return -1;
    int p[2];
    if (pipe(p) != 0) return -1;
    (void)fcntl(p[0], F_SETFL, O_NONBLOCK);
    (void)fcntl(p[0], F_SETFD, FD_CLOEXEC);
    /* prefer UTF-8 text, else UTF8_STRING, else text/plain, else the first */
    const char *mime = NULL;
    int best = 99;
    for (int i = 0; i < src->nmimes; i++) {
        int score = 5;
        if (strstr(src->mimes[i], "utf-8") || strstr(src->mimes[i], "UTF-8")) score = 1;
        else if (!strcmp(src->mimes[i], "UTF8_STRING")) score = 2;
        else if (!strncmp(src->mimes[i], "text/plain", 10)) score = 3;
        if (score < best) {
            best = score;
            mime = src->mimes[i];
        }
    }
    if (!mime) {
        close(p[0]);
        close(p[1]);
        return -1;
    }
    s->clip_pipe_fd = p[0];
    free(s->clip_fetch_buf);
    s->clip_fetch_buf = NULL;
    s->clip_fetch_len = s->clip_fetch_cap = 0;
    awk_ev_begin(src->cl, src->obj->id, 1); /* wl_data_source.send(mime, fd) */
    awk_ev_str(src->cl, mime);
    awk_ev_end_fd(src->cl, p[1]);
    awk_flush(src->cl);
    return 0;
}

void awk_clipboard_on_readable(struct aokwl_server *s) {
    char tmp[8192];
    bool done = false;
    for (;;) {
        ssize_t n = read(s->clip_pipe_fd, tmp, sizeof(tmp));
        if (n > 0) {
            if (s->clip_fetch_len + (size_t)n + 1 > s->clip_fetch_cap) {
                size_t ncap = s->clip_fetch_cap ? s->clip_fetch_cap * 2 : 4096;
                while (ncap < s->clip_fetch_len + (size_t)n + 1) ncap *= 2;
                char *nb = realloc(s->clip_fetch_buf, ncap);
                if (!nb) {
                    done = true;
                    break;
                }
                s->clip_fetch_buf = nb;
                s->clip_fetch_cap = ncap;
            }
            memcpy(s->clip_fetch_buf + s->clip_fetch_len, tmp, (size_t)n);
            s->clip_fetch_len += (size_t)n;
            continue;
        }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return; /* more later */
        done = true; /* EOF or error */
        break;
    }
    if (!done) return;
    close(s->clip_pipe_fd);
    s->clip_pipe_fd = -1;
    if (s->clip_fetch_buf) s->clip_fetch_buf[s->clip_fetch_len] = 0;
    free(s->clip_data);
    s->clip_data = s->clip_fetch_buf;
    s->clip_len = s->clip_fetch_len;
    s->clip_fetch_buf = NULL;
    s->clip_fetch_len = s->clip_fetch_cap = 0;
    s->clip_serial++;
}
