/* core.c — AOKWayland host core: server lifecycle, client I/O, object table,
 * event encoding, frame buffer and input injection. Portable POSIX C11. */
#define _POSIX_C_SOURCE 200809L
/* Darwin hides CMSG_SPACE/CMSG_LEN/CMSG_DATA under a strict POSIX feature set;
 * _DARWIN_C_SOURCE exposes them (needed for SCM_RIGHTS in wk_ev_end_fd). */
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE 1
#endif
#include "aokwl_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#ifdef __APPLE__
#include <TargetConditionals.h>
#endif

#ifndef MSG_NOSIGNAL
#define AOKWL_NO_MSG_NOSIGNAL 1
#endif

/* ---- misc helpers --------------------------------------------------------- */
uint32_t awk_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint32_t)((uint64_t)ts.tv_sec * 1000u + (uint64_t)(ts.tv_nsec / 1000000));
}

static void set_error(struct aokwl_server *s, const char *what) {
    snprintf(s->error, sizeof(s->error), "%s: %s", what, strerror(errno));
}

static int set_nonblock_cloexec(int fd) {
    int fl = fcntl(fd, F_GETFL, 0);
    if (fl < 0) return -1;
    if (fcntl(fd, F_SETFL, fl | O_NONBLOCK) < 0) return -1;
    (void) fcntl(fd, F_SETFD, FD_CLOEXEC);
#ifdef SO_NOSIGPIPE
    {
        int one = 1;
        (void) setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    }
#endif
    return 0;
}

/* ---- object table --------------------------------------------------------- */
static size_t id_hash(uint32_t id, size_t cap) {
    uint32_t h = id * 2654435761u;
    h ^= h >> 15;
    return (size_t)h & (cap - 1);
}

static int objtab_grow(struct awk_objtab *t) {
    size_t ncap = t->cap ? t->cap * 2 : 32;
    struct awk_obj **ns = calloc(ncap, sizeof(*ns));
    if (!ns) return -1;
    for (size_t i = 0; i < t->cap; i++) {
        struct awk_obj *o = t->slots[i];
        if (o && o != (struct awk_obj *)(uintptr_t)1) {
            size_t j = id_hash(o->id, ncap);
            while (ns[j]) j = (j + 1) & (ncap - 1);
            ns[j] = o;
        }
    }
    free(t->slots);
    t->slots = ns;
    t->cap = ncap;
    return 0;
}

struct awk_obj *awk_obj_add(struct awk_client *cl, uint32_t id, const struct awk_iface *iface, void *data) {
    struct awk_objtab *t = &cl->objs;
    if (t->cap == 0 || (t->count + 1) * 10 >= t->cap * 7) {
        if (objtab_grow(t) < 0) return NULL;
    }
    struct awk_obj *o = calloc(1, sizeof(*o));
    if (!o) return NULL;
    o->id = id;
    o->version = 1;
    o->iface = iface;
    o->data = data;
    size_t j = id_hash(id, t->cap);
    for (;;) {
        struct awk_obj *cur = t->slots[j];
        if (!cur || cur == (struct awk_obj *)(uintptr_t)1) {
            t->slots[j] = o;
            t->count++;
            return o;
        }
        if (cur->id == id) { /* duplicate id: replace */
            free(o);
            return NULL;
        }
        j = (j + 1) & (t->cap - 1);
    }
}

struct awk_obj *awk_obj_find(struct awk_client *cl, uint32_t id) {
    struct awk_objtab *t = &cl->objs;
    if (t->cap == 0) return NULL;
    size_t j = id_hash(id, t->cap);
    for (size_t probes = 0; probes < t->cap; probes++) {
        struct awk_obj *cur = t->slots[j];
        if (!cur) return NULL;
        if (cur != (struct awk_obj *)(uintptr_t)1 && cur->id == id) return cur;
        j = (j + 1) & (t->cap - 1);
    }
    return NULL;
}

void awk_obj_remove(struct awk_client *cl, uint32_t id) {
    struct awk_objtab *t = &cl->objs;
    if (t->cap == 0) return;
    size_t j = id_hash(id, t->cap);
    for (size_t probes = 0; probes < t->cap; probes++) {
        struct awk_obj *cur = t->slots[j];
        if (!cur) return;
        if (cur != (struct awk_obj *)(uintptr_t)1 && cur->id == id) {
            t->slots[j] = (struct awk_obj *)(uintptr_t)1;
            t->count--;
            return;
        }
        j = (j + 1) & (t->cap - 1);
    }
}

void awk_objtab_free(struct awk_objtab *t) {
    free(t->slots);
    t->slots = NULL;
    t->cap = t->count = 0;
}

/* ---- event buffer --------------------------------------------------------- */
static int out_reserve(struct awk_client *cl, size_t extra) {
    if (cl->out_len + extra <= cl->out_cap) return 0;
    size_t ncap = cl->out_cap ? cl->out_cap : 256;
    while (ncap < cl->out_len + extra) ncap *= 2;
    uint8_t *nb = realloc(cl->out, ncap);
    if (!nb) return -1;
    cl->out = nb;
    cl->out_cap = ncap;
    return 0;
}

static void out_u32_raw(struct awk_client *cl, uint32_t v) {
    if (out_reserve(cl, 4) < 0) return;
    memcpy(cl->out + cl->out_len, &v, 4);
    cl->out_len += 4;
}

void awk_ev_begin(struct awk_client *cl, uint32_t obj_id, uint16_t opcode) {
    cl->ev_start = cl->out_len;
    out_u32_raw(cl, obj_id);
    out_u32_raw(cl, (uint32_t)opcode); /* size patched in awk_ev_end */
}

void awk_ev_u32(struct awk_client *cl, uint32_t v) { out_u32_raw(cl, v); }
void awk_ev_i32(struct awk_client *cl, int32_t v) { out_u32_raw(cl, (uint32_t)v); }
void awk_ev_fixed(struct awk_client *cl, int32_t fixed) { out_u32_raw(cl, (uint32_t)fixed); }

void awk_ev_str(struct awk_client *cl, const char *s) {
    if (!s) s = "";
    uint32_t n = (uint32_t)strlen(s) + 1;
    out_u32_raw(cl, n);
    if (out_reserve(cl, (size_t)((n + 3) & ~3u)) < 0) return;
    memcpy(cl->out + cl->out_len, s, n);
    memset(cl->out + cl->out_len + n, 0, ((n + 3) & ~3u) - n);
    cl->out_len += (n + 3) & ~3u;
}

void awk_ev_array(struct awk_client *cl, const void *data, uint32_t len) {
    out_u32_raw(cl, len);
    uint32_t padded = (len + 3) & ~3u;
    if (out_reserve(cl, padded) < 0) return;
    if (len) memcpy(cl->out + cl->out_len, data, len);
    if (padded > len) memset(cl->out + cl->out_len + len, 0, padded - len);
    cl->out_len += padded;
}

static void ev_patch_size(struct awk_client *cl) {
    uint32_t size = (uint32_t)(cl->out_len - cl->ev_start);
    uint32_t hdr;
    memcpy(&hdr, cl->out + cl->ev_start + 4, 4);
    hdr = (hdr & 0xffffu) | (size << 16);
    memcpy(cl->out + cl->ev_start + 4, &hdr, 4);
}

void awk_ev_end(struct awk_client *cl) { ev_patch_size(cl); }

void awk_ev_end_fd(struct awk_client *cl, int fd) {
    ev_patch_size(cl);
    if (fd < 0) return;
    if (cl->fdmsg_count >= (int)(sizeof(cl->fdmsg) / sizeof(cl->fdmsg[0]))) {
        close(fd);
        return;
    }
    cl->fdmsg[cl->fdmsg_count].end = cl->out_len;
    cl->fdmsg[cl->fdmsg_count].fd = fd;
    cl->fdmsg_count++;
}

/* ---- reading arguments ---------------------------------------------------- */
uint32_t awk_rd_u32(struct awk_cursor *c) {
    uint32_t v = 0;
    if (c->pos + 4 <= c->len) memcpy(&v, c->data + c->pos, 4);
    c->pos += 4;
    return v;
}

int32_t awk_rd_i32(struct awk_cursor *c) { return (int32_t)awk_rd_u32(c); }

uint32_t awk_rd_obj(struct awk_cursor *c) { return awk_rd_u32(c); }

char *awk_rd_str(struct awk_cursor *c, char *dst, size_t dstlen) {
    uint32_t n = awk_rd_u32(c);
    const char *src = (const char *)(c->data + c->pos);
    size_t avail = c->pos < c->len ? c->len - c->pos : 0;
    if (dstlen) dst[0] = '\0';
    if (n > 0 && n <= avail && dstlen) {
        size_t cp = n < dstlen ? n : dstlen - 1;
        memcpy(dst, src, cp);
        dst[cp] = '\0';
    }
    c->pos += (n + 3) & ~3u;
    return dst;
}

const void *awk_rd_array(struct awk_cursor *c, uint32_t *len) {
    uint32_t n = awk_rd_u32(c);
    const void *p = c->data + c->pos;
    if (len) *len = n;
    c->pos += (n + 3) & ~3u;
    return p;
}

int awk_rd_fd(struct awk_cursor *c) {
    struct awk_client *cl = c->cl;
    c->fds_used++;
    if (!cl || cl->rfd_next >= cl->rfd_count) return -1;
    return cl->rfd[cl->rfd_next++];
}

void awk_rd_skip(struct awk_cursor *c, size_t n) { c->pos += n; }

/* ---- writing to a client -------------------------------------------------- */
void awk_flush(struct awk_client *cl) {
    if (cl->dead) return; /* a closing client only gets its final error (step()) */
    while (cl->out_off < cl->out_len) {
        size_t end = cl->out_len;
        int usefd = -1;
        if (cl->fdmsg_sent < cl->fdmsg_count) {
            end = cl->fdmsg[cl->fdmsg_sent].end;
            usefd = cl->fdmsg[cl->fdmsg_sent].fd;
        }
        struct iovec iov;
        iov.iov_base = cl->out + cl->out_off;
        iov.iov_len = end - cl->out_off;
        struct msghdr mh;
        memset(&mh, 0, sizeof(mh));
        mh.msg_iov = &iov;
        mh.msg_iovlen = 1;
        union {
            struct cmsghdr h;
            char b[CMSG_SPACE(sizeof(int))];
        } ctl;
        int flags = 0;
#ifdef MSG_NOSIGNAL
        flags |= MSG_NOSIGNAL;
#endif
        if (usefd >= 0 && !cl->fd_part_sent) {
            memset(&ctl, 0, sizeof(ctl));
            mh.msg_control = ctl.b;
            mh.msg_controllen = sizeof(ctl.b);
            struct cmsghdr *cm = CMSG_FIRSTHDR(&mh);
            cm->cmsg_level = SOL_SOCKET;
            cm->cmsg_type = SCM_RIGHTS;
            cm->cmsg_len = CMSG_LEN(sizeof(int));
            memcpy(CMSG_DATA(cm), &usefd, sizeof(int));
        }
        ssize_t n = sendmsg(cl->fd, &mh, flags);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                cl->want_write = true;
                return;
            }
            cl->dead = true;
            return;
        }
        if (n == 0) {
            cl->dead = true;
            return;
        }
        cl->out_off += (size_t)n;
        if (usefd >= 0) {
            cl->fd_part_sent = true;
            if (cl->out_off == end) {
                close(cl->fdmsg[cl->fdmsg_sent].fd);
                cl->fdmsg_sent++;
                cl->fd_part_sent = false;
            }
        }
    }
    cl->out_len = cl->out_off = 0;
    cl->fdmsg_count = cl->fdmsg_sent = 0;
    cl->fd_part_sent = false;
    cl->want_write = false;
}

static void client_close_pending_fds(struct awk_client *cl) {
    while (cl->fdmsg_sent < cl->fdmsg_count) {
        if (cl->fdmsg[cl->fdmsg_sent].fd >= 0) close(cl->fdmsg[cl->fdmsg_sent].fd);
        cl->fdmsg_sent++;
    }
    for (int i = cl->rfd_next; i < cl->rfd_count; i++) close(cl->rfd[i]);
    cl->rfd_count = cl->rfd_next = 0;
    cl->fdmsg_count = cl->fdmsg_sent = 0;
    cl->fd_part_sent = false;
}

/* ---- display error and object destruction --------------------------------- */
void awk_display_error(struct awk_client *cl, uint32_t obj_id, uint32_t code, const char *msg) {
    if (cl && cl->s) {
        snprintf(cl->s->proto_error, sizeof(cl->s->proto_error), "%s (object %u)",
                 msg ? msg : "protocol error", obj_id);
        cl->s->proto_error_code = code;
        cl->s->proto_error_count++;
    }
    awk_ev_begin(cl, 1, 0); /* wl_display.error */
    awk_ev_u32(cl, obj_id);
    awk_ev_u32(cl, code);
    awk_ev_str(cl, msg ? msg : "");
    awk_ev_end(cl);
}

void awk_destroy_obj(struct awk_client *cl, struct awk_obj *obj) {
    if (!obj) return;
    uint32_t id = obj->id;
    awk_obj_remove(cl, id);
    awk_ev_begin(cl, 1, 1); /* wl_display.delete_id */
    awk_ev_u32(cl, id);
    awk_ev_end(cl);
    free(obj);
}

/* ---- client lifetime ------------------------------------------------------ */
static void client_free_resources(struct awk_client *cl) {
    struct aokwl_server *s = cl->s;
    struct awk_objtab *t = &cl->objs;
    for (size_t i = 0; i < t->cap; i++) {
        struct awk_obj *o = t->slots[i];
        if (!o || o == (struct awk_obj *)(uintptr_t)1) continue;
        if (o->iface && o->iface->free_data) o->iface->free_data(cl, o);
        free(o);
        t->slots[i] = NULL;
    }
    if (s->kbd_client == cl) {
        s->kbd_client = NULL;
        s->kbd_surface = NULL;
    }
    cl->focused = NULL;
    cl->pointer_focus = NULL;
}

static void client_remove(struct aokwl_server *s, struct awk_client *cl) {
    struct awk_client **pp = &s->clients;
    while (*pp && *pp != cl) pp = &(*pp)->next;
    if (*pp) *pp = cl->next;
    client_close_pending_fds(cl);
    client_free_resources(cl);
    awk_objtab_free(&cl->objs);
    if (cl->fd >= 0) close(cl->fd);
    free(cl->in);
    free(cl->out);
    free(cl);
}

static struct awk_client *client_new(struct aokwl_server *s, int fd) {
    struct awk_client *cl = calloc(1, sizeof(*cl));
    if (!cl) return NULL;
    cl->s = s;
    cl->fd = fd;
    cl->next = s->clients;
    s->clients = cl;
    /* wl_display is id 1 without a request creating it (libwayland reserves 1) */
    struct awk_obj *disp = awk_obj_add(cl, 1, &awk_wl_display_iface, NULL);
    if (disp) disp->version = 1;
    return cl;
}

/* Read whatever is available; returns bytes read, 0 on EOF/error (dead). */
static ssize_t client_read(struct awk_client *cl) {
    ssize_t total = 0;
    for (;;) {
        /* compact the consumed prefix */
        if (cl->in_off > 0 && cl->in_off == cl->in_len) {
            cl->in_off = cl->in_len = 0;
        } else if (cl->in_off > 65536) {
            memmove(cl->in, cl->in + cl->in_off, cl->in_len - cl->in_off);
            cl->in_len -= cl->in_off;
            cl->in_off = 0;
        }
        if (cl->in_cap - cl->in_len < 4096) {
            size_t ncap = cl->in_cap ? cl->in_cap * 2 : 8192;
            if (ncap < cl->in_len + 4096) ncap = cl->in_len + 4096;
            uint8_t *nb = realloc(cl->in, ncap);
            if (!nb) return total;
            cl->in = nb;
            cl->in_cap = ncap;
        }
        struct iovec iov;
        iov.iov_base = cl->in + cl->in_len;
        iov.iov_len = cl->in_cap - cl->in_len;
        union {
            struct cmsghdr h;
            char b[CMSG_SPACE(sizeof(int) * 16)];
        } ctl;
        struct msghdr mh;
        memset(&mh, 0, sizeof(mh));
        mh.msg_iov = &iov;
        mh.msg_iovlen = 1;
        mh.msg_control = ctl.b;
        mh.msg_controllen = sizeof(ctl.b);
        int flags = 0;
#ifdef MSG_NOSIGNAL
        flags |= MSG_NOSIGNAL;
#endif
        ssize_t n = recvmsg(cl->fd, &mh, flags);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) break;
            cl->dead = true;
            return total;
        }
        if (n == 0) {
            cl->dead = true;
            return total;
        }
        cl->in_len += (size_t)n;
        total += n;
        for (struct cmsghdr *cm = CMSG_FIRSTHDR(&mh); cm; cm = CMSG_NXTHDR(&mh, cm)) {
            if (cm->cmsg_level != SOL_SOCKET || cm->cmsg_type != SCM_RIGHTS) continue;
            int nf = (int)((cm->cmsg_len - CMSG_LEN(0)) / sizeof(int));
            int fds[16];
            memcpy(fds, CMSG_DATA(cm), sizeof(int) * (size_t)nf);
            for (int i = 0; i < nf; i++) {
                if (cl->rfd_count < (int)(sizeof(cl->rfd) / sizeof(cl->rfd[0]))) {
                    cl->rfd[cl->rfd_count++] = fds[i];
                } else {
                    close(fds[i]);
                }
            }
        }
        if (mh.msg_flags & MSG_CTRUNC) cl->dead = true;
    }
    return total;
}

/* Dispatch complete messages in the receive buffer. Returns messages handled. */
static int client_dispatch(struct awk_client *cl) {
    int handled = 0;
    while (!cl->dead && cl->in_len - cl->in_off >= 8) {
        uint32_t id, hdr;
        memcpy(&id, cl->in + cl->in_off, 4);
        memcpy(&hdr, cl->in + cl->in_off + 4, 4);
        uint32_t size = hdr >> 16;
        uint16_t opcode = (uint16_t)(hdr & 0xffff);
        if (size < 8 || (size & 3u) != 0) {
            awk_display_error(cl, id, 1 /* wl_display error: invalid method */, "malformed message size");
            cl->dead = true;
            break;
        }
        if ((size_t)size > cl->in_len - cl->in_off) break; /* wait for the rest */
        struct awk_obj *obj = awk_obj_find(cl, id);
        if (!obj) {
            awk_display_error(cl, id, 0 /* invalid object */, "unknown object");
            cl->dead = true;
            break;
        }
        if (obj->iface->request_count > 0 && (int)opcode >= obj->iface->request_count) {
            awk_display_error(cl, id, 1 /* invalid method */, "unknown opcode");
            cl->dead = true;
            break;
        }
        struct awk_cursor c;
        c.data = cl->in + cl->in_off + 8;
        c.len = size - 8;
        c.pos = 0;
        c.cl = cl;
        c.fds_used = 0;
        obj->iface->request(cl, obj, opcode, &c);
        cl->in_off += size;
        handled++;
    }
    if (cl->in_off == cl->in_len) {
        cl->in_off = cl->in_len = 0;
        /* every fd received so far was consumed or is stale */
        for (int i = cl->rfd_next; i < cl->rfd_count; i++) close(cl->rfd[i]);
        cl->rfd_count = cl->rfd_next = 0;
    }
    return handled;
}

/* ---- frame presentation --------------------------------------------------- */
static void present_if_dirty(struct aokwl_server *s) {
    if (!s->dirty) return;
    s->dirty = false;
    s->frame_serial++;
    s->frame.pixels = s->pixels;
    s->frame.width = s->width;
    s->frame.height = s->height;
    s->frame.stride = s->stride;
    s->frame.serial = s->frame_serial;
    if (s->backend.present) s->backend.present(s->backend.ctx, &s->frame);
}

/* ---- public: lifecycle ---------------------------------------------------- */
aokwl_server *aokwl_server_create(int width, int height) {
    if (width <= 0 || height <= 0) return NULL;
    struct aokwl_server *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->width = width;
    s->height = height;
    s->stride = width;
    s->pixels = calloc((size_t)width * (size_t)height, sizeof(uint32_t));
    if (!s->pixels) {
        free(s);
        return NULL;
    }
    s->listen_fd = -1;
    s->clip_pipe_fd = -1;
    snprintf(s->error, sizeof(s->error), "no error");
    return s;
}

void aokwl_server_destroy(aokwl_server *s) {
    if (!s) return;
    while (s->clients) client_remove(s, s->clients);
    if (s->listen_fd >= 0) close(s->listen_fd);
    if (s->clip_pipe_fd >= 0) close(s->clip_pipe_fd);
    free(s->clip_data);
    free(s->clip_fetch_buf);
    if (s->socket_path[0]) unlink(s->socket_path);
    free(s->pixels);
    free(s);
}

const char *aokwl_server_error(const aokwl_server *s) {
    return s ? s->error : "no server";
}

int aokwl_server_listen(aokwl_server *s, const char *socket_path) {
    if (!s || !socket_path) return -1;
    struct sockaddr_un sa;
    memset(&sa, 0, sizeof(sa));
    sa.sun_family = AF_UNIX;
    if (strlen(socket_path) >= sizeof(sa.sun_path)) {
        snprintf(s->error, sizeof(s->error), "socket path too long: %s", socket_path);
        return -1;
    }
    strcpy(sa.sun_path, socket_path);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        set_error(s, "socket");
        return -1;
    }
    (void) unlink(socket_path);
    if (bind(fd, (struct sockaddr *)&sa, (socklen_t)sizeof(sa)) < 0) {
        set_error(s, "bind");
        close(fd);
        return -1;
    }
    (void) chmod(socket_path, 0666);
    if (listen(fd, 16) < 0) {
        set_error(s, "listen");
        close(fd);
        unlink(socket_path);
        return -1;
    }
    if (set_nonblock_cloexec(fd) < 0) {
        set_error(s, "fcntl");
        close(fd);
        unlink(socket_path);
        return -1;
    }
    s->listen_fd = fd;
    snprintf(s->socket_path, sizeof(s->socket_path), "%s", socket_path);
    return 0;
}

void aokwl_server_set_backend(aokwl_server *s, const aokwl_backend *backend) {
    if (!s) return;
    if (backend) {
        s->backend = *backend;
    } else {
        memset(&s->backend, 0, sizeof(s->backend));
    }
}

static void accept_clients(struct aokwl_server *s) {
    for (;;) {
        int cfd = accept(s->listen_fd, NULL, NULL);
        if (cfd < 0) {
            if (errno == EINTR) continue;
            break; /* EAGAIN or a real error */
        }
        int n = 0;
        for (struct awk_client *c = s->clients; c; c = c->next) n++;
        if (n >= AOKWL_MAX_CLIENTS) {
            close(cfd);
            continue;
        }
        if (set_nonblock_cloexec(cfd) < 0 || !client_new(s, cfd)) {
            close(cfd);
        }
    }
}

int aokwl_server_step(aokwl_server *s, int timeout_ms) {
    if (!s) return -1;
    struct pollfd pfds[AOKWL_MAX_CLIENTS + 3];
    struct awk_client *cls[AOKWL_MAX_CLIENTS + 1];
    int n = 0;
    if (s->listen_fd >= 0) {
        pfds[n].fd = s->listen_fd;
        pfds[n].events = POLLIN;
        pfds[n].revents = 0;
        n++;
    }
    int nc = 0;
    for (struct awk_client *c = s->clients; c && nc < AOKWL_MAX_CLIENTS; c = c->next) {
        cls[nc] = c;
        pfds[n].fd = c->fd;
        pfds[n].events = POLLIN | (c->out_off < c->out_len ? POLLOUT : 0);
        pfds[n].revents = 0;
        n++;
        nc++;
    }
    int pipe_idx = -1;
    if (s->clip_pipe_fd >= 0) {
        pipe_idx = n;
        pfds[n].fd = s->clip_pipe_fd;
        pfds[n].events = POLLIN;
        pfds[n].revents = 0;
        n++;
    }
    if (n == 0) return 0;
    int pr = poll(pfds, (nfds_t)n, timeout_ms);
    if (pr < 0) {
        if (errno == EINTR) return 0;
        set_error(s, "poll");
        return -1;
    }
    int handled = 0;
    int idx = 0;
    if (s->listen_fd >= 0) {
        if (pfds[0].revents & (POLLIN | POLLERR | POLLHUP)) accept_clients(s);
        idx = 1;
    }
    for (int i = 0; i < nc; i++) {
        struct awk_client *cl = cls[i];
        int rev = pfds[idx + i].revents;
        if (rev & (POLLIN | POLLHUP | POLLERR)) {
            if (rev & POLLIN) {
                (void) client_read(cl);
                handled += client_dispatch(cl);
            } else {
                /* HUP/ERR without POLLIN: read what is left, then it becomes dead */
                (void) client_read(cl);
                if (!cl->dead) handled += client_dispatch(cl);
                cl->dead = true;
            }
        }
        if (!cl->dead && rev & POLLOUT) awk_flush(cl);
        if (!cl->dead && cl->out_len > cl->out_off) awk_flush(cl);
    }
    /* clients about to be closed still get their final wl_display.error */
    for (int i = 0; i < nc; i++) {
        struct awk_client *cl = cls[i];
        if (cl->dead && cl->out_len > cl->out_off) {
            bool was_dead = cl->dead;
            cl->dead = false;
            awk_flush(cl);
            cl->dead = was_dead || cl->dead;
        }
    }
    /* remove dead clients */
    struct awk_client *c = s->clients;
    while (c) {
        struct awk_client *next = c->next;
        if (c->dead) client_remove(s, c);
        c = next;
    }
    if (pipe_idx >= 0 && (pfds[pipe_idx].revents & (POLLIN | POLLHUP | POLLERR)))
        awk_clipboard_on_readable(s);
    if (s->selection_dirty) {
        s->selection_dirty = false;
        awk_selection_broadcast(s);
    }
    present_if_dirty(s);
    return handled;
}

void aokwl_server_run(aokwl_server *s) {
    if (!s) return;
    s->running = true;
    s->stop_requested = false;
    while (!s->stop_requested) {
        int r = aokwl_server_step(s, 50);
        if (r < 0) break;
    }
    s->running = false;
}

void aokwl_server_stop(aokwl_server *s) {
    if (s) s->stop_requested = true;
}

int aokwl_server_client_count(const aokwl_server *s) {
    int n = 0;
    if (!s) return 0;
    for (struct awk_client *c = s->clients; c; c = c->next) n++;
    return n;
}

const aokwl_frame *aokwl_server_frame(const aokwl_server *s) {
    if (!s) return NULL;
    return &s->frame;
}

const char *aokwl_server_last_protocol_error(const aokwl_server *s) {
    return (s && s->proto_error[0]) ? s->proto_error : "";
}

unsigned aokwl_server_protocol_error_count(const aokwl_server *s) {
    return s ? s->proto_error_count : 0;
}

int aokwl_server_output_size(const aokwl_server *s, int *width, int *height) {
    if (!s) return -1;
    if (width) *width = s->width;
    if (height) *height = s->height;
    return 0;
}

static void send_configure_all(struct aokwl_server *s);

int aokwl_server_resize(aokwl_server *s, int width, int height) {
    if (!s || width <= 0 || height <= 0) return -1;
    if (width == s->width && height == s->height) return 0;
    uint32_t *np = calloc((size_t)width * (size_t)height, sizeof(uint32_t));
    if (!np) return -1;
    free(s->pixels);
    s->pixels = np;
    s->width = width;
    s->height = height;
    s->stride = width;
    s->dirty = true;
    if (s->backend.resized) s->backend.resized(s->backend.ctx, width, height);
    send_configure_all(s);
    return 0;
}

/* ---- input injection ------------------------------------------------------ */
uint32_t awk_next_serial(struct aokwl_server *s) { return ++s->serial; }

/* The surface of the client that has (or last had) keyboard focus. */
static struct awk_surface *active_surface(struct aokwl_server *s) {
    if (s->kbd_client && s->kbd_client->focused) return s->kbd_client->focused;
    for (struct awk_client *c = s->clients; c; c = c->next) {
        for (size_t i = 0; i < c->objs.cap; i++) {
            struct awk_obj *o = c->objs.slots[i];
            if (!o || o == (struct awk_obj *)(uintptr_t)1) continue;
            if (o->iface == &awk_xdg_toplevel_iface && o->data) {
                struct awk_toplevel *tl = o->data;
                if (tl->xdg && tl->xdg->surface && tl->xdg->surface->mapped) return tl->xdg->surface;
            }
        }
    }
    return NULL;
}

static void send_configure_all(struct aokwl_server *s) {
    for (struct awk_client *c = s->clients; c; c = c->next) {
        for (size_t i = 0; i < c->objs.cap; i++) {
            struct awk_obj *o = c->objs.slots[i];
            if (!o || o == (struct awk_obj *)(uintptr_t)1) continue;
            if (o->iface == &awk_xdg_toplevel_iface && o->data) {
                struct awk_toplevel *tl = o->data;
                if (tl->xdg && tl->xdg->surface && tl->xdg->surface->mapped)
                    awk_send_configure(c, tl->xdg->surface);
            }
        }
        awk_flush(c);
    }
}

void aokwl_server_pointer_motion(aokwl_server *s, double x, double y) {
    if (!s) return;
    uint32_t time = awk_now_ms();
    s->pointer_x = x;
    s->pointer_y = y;
    s->pointer_valid = true;
    struct awk_surface *surf = active_surface(s);
    if (!surf) return;
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->pointer) continue;
        if (c->pointer_focus != surf) {
            if (c->pointer_focus) {
                awk_ev_begin(c, c->pointer->id, 1); /* leave */
                awk_ev_u32(c, awk_next_serial(s));
                awk_ev_u32(c, c->pointer_focus->obj->id);
                awk_ev_end(c);
            }
            c->pointer_focus = surf;
            awk_ev_begin(c, c->pointer->id, 0); /* enter */
            awk_ev_u32(c, awk_next_serial(s));
            awk_ev_u32(c, surf->obj->id);
            awk_ev_fixed(c, (int32_t)(x * 256.0));
            awk_ev_fixed(c, (int32_t)(y * 256.0));
            awk_ev_end(c);
            if (c->pointer->version >= 5) {
                awk_ev_begin(c, c->pointer->id, 5); /* frame */
                awk_ev_end(c);
            }
        }
        awk_ev_begin(c, c->pointer->id, 2); /* motion */
        awk_ev_u32(c, time);
        awk_ev_fixed(c, (int32_t)(x * 256.0));
        awk_ev_fixed(c, (int32_t)(y * 256.0));
        awk_ev_end(c);
        if (c->pointer->version >= 5) {
            awk_ev_begin(c, c->pointer->id, 5);
            awk_ev_end(c);
        }
        awk_flush(c);
    }
    awk_dnd_pointer_motion(s, x, y);
}

void aokwl_server_pointer_button(aokwl_server *s, uint32_t button, int pressed) {
    if (!s) return;
    uint32_t time = awk_now_ms();
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->pointer || !c->pointer_focus) continue;
        awk_ev_begin(c, c->pointer->id, 3); /* button */
        awk_ev_u32(c, awk_next_serial(s));
        awk_ev_u32(c, time);
        awk_ev_u32(c, button);
        awk_ev_u32(c, pressed ? 1u : 0u);
        awk_ev_end(c);
        if (c->pointer->version >= 5) {
            awk_ev_begin(c, c->pointer->id, 5);
            awk_ev_end(c);
        }
        awk_flush(c);
    }
    awk_dnd_pointer_button(s, pressed);
}

void aokwl_server_pointer_axis(aokwl_server *s, uint32_t axis, double value) {
    if (!s) return;
    uint32_t time = awk_now_ms();
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->pointer || !c->pointer_focus) continue;
        awk_ev_begin(c, c->pointer->id, 4); /* axis */
        awk_ev_u32(c, time);
        awk_ev_u32(c, axis);
        awk_ev_fixed(c, (int32_t)(value * 256.0));
        awk_ev_end(c);
        if (c->pointer->version >= 5) {
            awk_ev_begin(c, c->pointer->id, 5);
            awk_ev_end(c);
        }
        awk_flush(c);
    }
}

void aokwl_server_pointer_leave(aokwl_server *s) {
    if (!s) return;
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->pointer || !c->pointer_focus) continue;
        awk_ev_begin(c, c->pointer->id, 1);
        awk_ev_u32(c, awk_next_serial(s));
        awk_ev_u32(c, c->pointer_focus->obj->id);
        awk_ev_end(c);
        c->pointer_focus = NULL;
        awk_flush(c);
    }
}

/* xkb modifier masks of the embedded evdev/us keymap:
 * Shift=1, Lock=2, Control=4, Mod1(Alt)=8, Mod4(Super)=0x40 */
static void update_mods_from_key(struct aokwl_server *s, uint32_t key, int pressed) {
    uint32_t bit = 0;
    switch (key) {
        case 42: case 54: bit = 0x01; break;  /* LEFTSHIFT, RIGHTSHIFT */
        case 29: case 97: bit = 0x04; break;  /* LEFTCTRL, RIGHTCTRL */
        case 56: case 100: bit = 0x08; break; /* LEFTALT, RIGHTALT */
        case 125: case 126: bit = 0x40; break; /* LEFTMETA, RIGHTMETA */
        case 58: /* CAPSLOCK toggles lock on press */
            if (pressed) s->mods_locked ^= 0x02;
            return;
        default: return;
    }
    if (pressed) s->mods_depressed |= bit;
    else s->mods_depressed &= ~bit;
}

static void send_modifiers(struct awk_client *c, struct aokwl_server *s) {
    if (!c->keyboard) return;
    awk_ev_begin(c, c->keyboard->id, 4); /* wl_keyboard.modifiers */
    awk_ev_u32(c, awk_next_serial(s));
    awk_ev_u32(c, s->mods_depressed);
    awk_ev_u32(c, s->mods_latched);
    awk_ev_u32(c, s->mods_locked);
    awk_ev_u32(c, s->mods_group);
    awk_ev_end(c);
}

void aokwl_server_keyboard_key(aokwl_server *s, uint32_t keycode, int pressed) {
    if (!s) return;
    uint32_t time = awk_now_ms();
    update_mods_from_key(s, keycode, pressed);
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->keyboard || !c->focused) continue;
        awk_ev_begin(c, c->keyboard->id, 3); /* key */
        awk_ev_u32(c, awk_next_serial(s));
        awk_ev_u32(c, time);
        awk_ev_u32(c, keycode);
        awk_ev_u32(c, pressed ? 1u : 0u);
        awk_ev_end(c);
        send_modifiers(c, s);
        awk_flush(c);
    }
}

void aokwl_server_keyboard_modifiers(aokwl_server *s, uint32_t depressed, uint32_t latched,
                                     uint32_t locked, uint32_t group) {
    if (!s) return;
    s->mods_depressed = depressed;
    s->mods_latched = latched;
    s->mods_locked = locked;
    s->mods_group = group;
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->keyboard || !c->focused) continue;
        send_modifiers(c, s);
        awk_flush(c);
    }
}


/* ---- touch injection ------------------------------------------------------ */
void aokwl_server_touch_down(aokwl_server *s, int32_t id, double x, double y) {
    if (!s) return;
    struct awk_surface *surf = active_surface(s);
    if (!surf) return;
    uint32_t time = awk_now_ms();
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->touch) continue;
        awk_ev_begin(c, c->touch->id, 0); /* wl_touch.down */
        awk_ev_u32(c, awk_next_serial(s));
        awk_ev_u32(c, time);
        awk_ev_u32(c, surf->obj->id);
        awk_ev_i32(c, id);
        awk_ev_fixed(c, (int32_t)(x * 256.0));
        awk_ev_fixed(c, (int32_t)(y * 256.0));
        awk_ev_end(c);
        awk_ev_begin(c, c->touch->id, 3); /* frame */
        awk_ev_end(c);
        awk_flush(c);
    }
}

void aokwl_server_touch_motion(aokwl_server *s, int32_t id, double x, double y) {
    if (!s) return;
    uint32_t time = awk_now_ms();
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->touch) continue;
        awk_ev_begin(c, c->touch->id, 2); /* wl_touch.motion */
        awk_ev_u32(c, time);
        awk_ev_i32(c, id);
        awk_ev_fixed(c, (int32_t)(x * 256.0));
        awk_ev_fixed(c, (int32_t)(y * 256.0));
        awk_ev_end(c);
        awk_ev_begin(c, c->touch->id, 3); /* frame */
        awk_ev_end(c);
        awk_flush(c);
    }
}

void aokwl_server_touch_up(aokwl_server *s, int32_t id) {
    if (!s) return;
    uint32_t time = awk_now_ms();
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->touch) continue;
        awk_ev_begin(c, c->touch->id, 1); /* wl_touch.up */
        awk_ev_u32(c, awk_next_serial(s));
        awk_ev_u32(c, time);
        awk_ev_i32(c, id);
        awk_ev_end(c);
        awk_ev_begin(c, c->touch->id, 3); /* frame */
        awk_ev_end(c);
        awk_flush(c);
    }
}

void aokwl_server_touch_cancel(aokwl_server *s) {
    if (!s) return;
    for (struct awk_client *c = s->clients; c; c = c->next) {
        if (!c->touch) continue;
        awk_ev_begin(c, c->touch->id, 4); /* wl_touch.cancel */
        awk_ev_end(c);
        awk_ev_begin(c, c->touch->id, 3); /* frame */
        awk_ev_end(c);
        awk_flush(c);
    }
}
