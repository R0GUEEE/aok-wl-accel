/* subcompositor.c — wl_subcompositor / wl_subsurface. */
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

/* ---- wl_subcompositor / wl_subsurface ------------------------------------ */
void subsurface_free_data(struct awk_client *cl, struct awk_obj *obj) {
    (void) cl;
    struct awk_subsurface *ss = obj->data;
    obj->data = NULL;
    if (!ss) return;
    if (ss->parent) {
        struct awk_subsurface **pp = &ss->parent->children;
        while (*pp && *pp != ss) pp = &(*pp)->next_sibling;
        if (*pp) *pp = ss->next_sibling;
    }
    if (ss->surface) {
        if (ss->surface->sub == ss) ss->surface->sub = NULL;
    }
    free(ss);
}

static void subsurface_unlink(struct awk_subsurface *ss) {
    if (ss->parent) {
        struct awk_subsurface **pp = &ss->parent->children;
        while (*pp && *pp != ss) pp = &(*pp)->next_sibling;
        if (*pp) *pp = ss->next_sibling;
    }
    ss->next_sibling = NULL;
}

/* Move ss next to sibling in the parent's list: after it (above) or before it (below). */
static void subsurface_place(struct awk_subsurface *ss, struct awk_subsurface *sib, bool above) {
    if (!ss->parent || !sib || sib == ss || sib->parent != ss->parent) return;
    struct awk_surface *parent = ss->parent;
    subsurface_unlink(ss);
    struct awk_subsurface **pp = &parent->children;
    if (above) {
        while (*pp && *pp != sib) pp = &(*pp)->next_sibling;
        if (*pp) {
            ss->next_sibling = sib->next_sibling;
            sib->next_sibling = ss;
            return;
        }
    } else {
        while (*pp && *pp != sib) pp = &(*pp)->next_sibling;
        if (*pp) {
            ss->next_sibling = *pp;
            *pp = ss;
            return;
        }
    }
    /* sibling not found in the list: append */
    pp = &parent->children;
    while (*pp) pp = &(*pp)->next_sibling;
    *pp = ss;
}

int wl_subcompositor_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                    struct awk_cursor *c) {
    switch (opcode) {
    case 0: /* destroy */
        awk_destroy_with_data(cl, obj);
        return 1;
    case 1: { /* get_subsurface(new_id id, object surface, object parent) */
        uint32_t id = awk_rd_obj(c);
        uint32_t sid = awk_rd_obj(c);
        uint32_t pid = awk_rd_obj(c);
        struct awk_obj *so = awk_obj_find(cl, sid);
        struct awk_obj *po = awk_obj_find(cl, pid);
        if (!so || so->iface != &awk_wl_surface_iface || !so->data) {
            awk_display_error(cl, obj->id, 0 /* bad_surface */, "wl_subcompositor: not a wl_surface");
            return 0;
        }
        if (!po || po->iface != &awk_wl_surface_iface || !po->data) {
            awk_display_error(cl, obj->id, 1 /* bad_parent */, "wl_subcompositor: parent is not a wl_surface");
            return 0;
        }
        struct awk_surface *child = so->data;
        struct awk_surface *parent = po->data;
        if (child == parent || child->sub || child->xdg_surface) {
            awk_display_error(cl, obj->id, 0 /* bad_surface */, "wl_subcompositor: surface already has a role");
            return 0;
        }
        struct awk_subsurface *ss = calloc(1, sizeof(*ss));
        if (!ss) return 0;
        ss->surface = child;
        ss->parent = parent;
        struct awk_obj *o = awk_new_obj(cl, id, &awk_wl_subsurface_iface, ss, 1);
        if (!o) {
            free(ss);
            return 0;
        }
        ss->obj = o;
        child->sub = ss;
        /* append to the parent's children (top of the stack) */
        struct awk_subsurface **pp = &parent->children;
        while (*pp) pp = &(*pp)->next_sibling;
        *pp = ss;
        return 0;
    }
    default:
        return 0;
    }
}

int wl_subsurface_request(struct awk_client *cl, struct awk_obj *obj, uint32_t opcode,
                                 struct awk_cursor *c) {
    struct awk_subsurface *ss = obj->data;
    switch (opcode) {
    case 0: /* destroy */
        awk_destroy_with_data(cl, obj);
        return 1;
    case 1: { /* set_position(int x, int y) */
        int32_t x = awk_rd_i32(c);
        int32_t y = awk_rd_i32(c);
        if (ss) {
            ss->x = x;
            ss->y = y;
        }
        return 0;
    }
    case 2: /* place_above(object sibling) */
    case 3: { /* place_below(object sibling) */
        uint32_t sib_id = awk_rd_obj(c);
        struct awk_obj *so = awk_obj_find(cl, sib_id);
        if (ss && so && so->iface == &awk_wl_surface_iface && so->data) {
            struct awk_surface *sib_surf = so->data;
            if (sib_surf->sub) subsurface_place(ss, sib_surf->sub, opcode == 2);
        }
        return 0;
    }
    case 4: /* set_sync */
    case 5: /* set_desync */
        return 0;
    default:
        return 0;
    }
}
