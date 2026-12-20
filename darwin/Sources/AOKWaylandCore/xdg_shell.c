/* xdg_shell.c — xdg-shell: wm_base, positioner, surface, toplevel, popup. */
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

/* ---- xdg-shell ------------------------------------------------------------ */
int xdg_wm_base_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c) {
    switch (opcode) {
    case 0: /* destroy */
        awk_destroy_with_data(cl, obj);
        return 1;
    case 1: { /* create_positioner(new_id id) */
        uint32_t id = awk_rd_obj(c);
        awk_new_obj(cl, id, &awk_xdg_positioner_iface, NULL, obj->version);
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
        struct awk_obj *o = awk_new_obj(cl, id, &awk_xdg_surface_iface, xdg, obj->version);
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

void xdg_positioner_free_data(struct awk_client *cl, struct awk_obj *obj) {
    (void) cl;
    obj->data = NULL;
}

int xdg_positioner_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                  struct awk_cursor *c) {
    (void) c;
    (void) cl;
    if (opcode == 0) {
        awk_destroy_with_data(cl, obj);
        return 1;
    }
    return 0;
}

void xdg_surface_free_data(struct awk_client *cl, struct awk_obj *obj) {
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

int xdg_surface_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                               struct awk_cursor *c) {
    struct awk_xdg_surface *xdg = obj->data;
    switch (opcode) {
    case 0: /* destroy */
        awk_destroy_with_data(cl, obj);
        return 1;
    case 1: { /* get_toplevel(new_id id) */
        uint32_t id = awk_rd_obj(c);
        if (!xdg) return 0;
        struct awk_toplevel *tl = calloc(1, sizeof(*tl));
        if (!tl) return 0;
        tl->xdg = xdg;
        struct awk_obj *o = awk_new_obj(cl, id, &awk_xdg_toplevel_iface, tl, obj->version);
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
        awk_new_obj(cl, id, &awk_xdg_popup_iface, NULL, obj->version);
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

void xdg_toplevel_free_data(struct awk_client *cl, struct awk_obj *obj) {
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

int xdg_toplevel_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                struct awk_cursor *c) {
    struct awk_toplevel *tl = obj->data;
    switch (opcode) {
    case 0: /* destroy */
        awk_destroy_with_data(cl, obj);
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

int xdg_popup_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                             struct awk_cursor *c) {
    (void) c;
    if (opcode == 0) {
        awk_destroy_with_data(cl, obj);
        return 1;
    }
    return 0;
}
