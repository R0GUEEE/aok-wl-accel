/* AWLSelfTest.c — loopback Wayland wire-protocol client (pure C11, POSIX).
 * See AWLSelfTest.h. No libwayland: every message is built and parsed by
 * hand, the same way the Python wire client in darwin/Tests/ is written. */
#define _POSIX_C_SOURCE 200809L
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE 1
#endif

#include "AWLSelfTest.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define SELFTEST_W 64
#define SELFTEST_H 48

enum {
    K_NONE = 0, K_DISPLAY, K_REGISTRY, K_CALLBACK, K_COMPOSITOR, K_SHM, K_SEAT,
    K_POINTER, K_KEYBOARD, K_SURFACE, K_XDG_WM, K_XDG_SURF, K_XDG_TL, K_SHM_POOL, K_BUFFER,
    K_TOUCH, K_DATA_DEVICE, K_DATA_SOURCE, K_DATA_OFFER,
};

struct objslot { uint32_t id; int kind; };

struct selftest {
    struct objslot objs[32];
    int nobjs;
    /* globals */
    uint32_t g_comp, g_comp_ver, g_shm, g_shm_ver, g_seat, g_seat_ver, g_wm, g_wm_ver, g_out, g_out_ver;
    int globals;
    /* seat / keyboard / pointer */
    uint32_t seat_caps;
    char seat_name[32];
    int repeat_rate, repeat_delay;
    int keymap_fmt, keymap_size, keymap_ok;
    int kbd_enter;
    struct { uint32_t key, state; } keys[8];
    int nkeys;
    uint32_t mods_dep[10];
    int nmods;
    int ptr_enter, ptr_motion, ptr_button_down, ptr_button_up, ptr_axis, ptr_frames;
    double ptr_enter_x, ptr_enter_y, ptr_motion_x, ptr_motion_y, ptr_axis_val;
    /* surface / xdg */
    uint32_t xdg_cfg_serial;
    int xdg_cfg_count, tl_cfg_count;
    int tl_cfg_w, tl_cfg_h;
    /* buffer / frame */
    int shm_formats, release_seen, frame_done, frame_cb_deleted;
    /* sync */
    int sync1_done, sync2_done, del100, del101;
    /* errors */
    int display_errors;
    char display_error_msg[96];
    int unknown_events;
    int pending_fd; /* fd popped from the SCM_RIGHTS queue for this event */
    /* touch */
    int touch_down, touch_motion, touch_up, touch_frames;
    double touch_x, touch_y;
    /* clipboard */
    uint32_t g_ddm, g_ddm_ver;
    int data_offer_events, mime_offers, have_utf8_offer, have_text_offer;
    uint32_t offer_id, selection_id;
    int selections_count, cancelled_seen, source_send_seen;
};

struct conn {
    int fd;
    uint8_t buf[65536];
    size_t len;
    int fds[8];
    int nfds, fd_next;
};

/* ---- small helpers -------------------------------------------------------- */
static uint64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)(ts.tv_nsec / 1000000);
}

static void add_obj(struct selftest *st, uint32_t id, int kind) {
    if (st->nobjs < (int)(sizeof(st->objs) / sizeof(st->objs[0]))) {
        st->objs[st->nobjs].id = id;
        st->objs[st->nobjs].kind = kind;
        st->nobjs++;
    }
}

static int kind_of(const struct selftest *st, uint32_t id) {
    for (int i = 0; i < st->nobjs; i++)
        if (st->objs[i].id == id) return st->objs[i].kind;
    return K_NONE;
}

struct rd { const uint8_t *p; size_t len, pos; };
static uint32_t rd_u32(struct rd *r) {
    uint32_t v = 0;
    if (r->pos + 4 <= r->len) memcpy(&v, r->p + r->pos, 4);
    r->pos += 4;
    return v;
}
static int32_t rd_i32(struct rd *r) { return (int32_t)rd_u32(r); }
static double rd_fixed(struct rd *r) { return (double)rd_i32(r) / 256.0; }
static void rd_str(struct rd *r, char *dst, size_t n) {
    uint32_t len = rd_u32(r);
    if (n) dst[0] = 0;
    if (n && len > 0 && r->pos < r->len) {
        size_t cp = len < n ? len : n - 1;
        memcpy(dst, r->p + r->pos, cp);
        dst[cp] = 0;
    }
    r->pos += (len + 3) & ~3u;
}
static void rd_array_skip(struct rd *r) {
    uint32_t len = rd_u32(r);
    r->pos += (len + 3) & ~3u;
}

static size_t put_u32(uint8_t *p, uint32_t v) { memcpy(p, &v, 4); return 4; }
static size_t put_i32(uint8_t *p, int32_t v) { memcpy(p, &v, 4); return 4; }
static size_t put_str(uint8_t *p, const char *s) {
    size_t n = strlen(s) + 1;
    memcpy(p, &(uint32_t){ (uint32_t)n }, 4);
    memcpy(p + 4, s, n);
    size_t pad = ((n + 3) & ~3u) - n;
    memset(p + 4 + n, 0, pad);
    return 4 + ((n + 3) & ~3u);
}

static int send_msg(struct conn *c, uint32_t obj, uint16_t op, const void *payload, size_t plen, int pass_fd) {
    uint8_t buf[512];
    if (8 + plen > sizeof(buf)) return -1;
    uint32_t hdr[2] = { obj, (uint32_t)(((8 + plen) << 16) | op) };
    memcpy(buf, hdr, 8);
    if (plen) memcpy(buf + 8, payload, plen);
    struct iovec iov = { buf, 8 + plen };
    struct msghdr mh;
    memset(&mh, 0, sizeof(mh));
    mh.msg_iov = &iov;
    mh.msg_iovlen = 1;
    union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int))]; } ctl;
    if (pass_fd >= 0) {
        memset(&ctl, 0, sizeof(ctl));
        mh.msg_control = ctl.b;
        mh.msg_controllen = sizeof(ctl.b);
        struct cmsghdr *cm = CMSG_FIRSTHDR(&mh);
        cm->cmsg_level = SOL_SOCKET;
        cm->cmsg_type = SCM_RIGHTS;
        cm->cmsg_len = CMSG_LEN(sizeof(int));
        memcpy(CMSG_DATA(cm), &pass_fd, sizeof(int));
    }
    int flags = 0;
#ifdef MSG_NOSIGNAL
    flags |= MSG_NOSIGNAL;
#endif
    ssize_t n = sendmsg(c->fd, &mh, flags);
    return n == (ssize_t)(8 + plen) ? 0 : -1;
}

/* ---- event handling -------------------------------------------------------- */
static void handle_event(struct selftest *st, uint32_t obj, uint32_t op, const uint8_t *p, size_t len) {
    struct rd r = { p, len, 0 };
    int kind = kind_of(st, obj);
    switch (kind) {
    case K_DISPLAY:
        if (op == 0) { /* error */
            uint32_t oid = rd_u32(&r), code = rd_u32(&r);
            (void)oid; (void)code;
            rd_str(&r, st->display_error_msg, sizeof(st->display_error_msg));
            st->display_errors++;
        } else if (op == 1) {
            uint32_t id = rd_u32(&r);
            if (id == 100) st->del100 = 1;
            if (id == 101) st->del101 = 1;
            if (id == 15) st->frame_cb_deleted = 1;
        }
        break;
    case K_REGISTRY:
        if (op == 0) { /* global */
            uint32_t name = rd_u32(&r);
            char iface[40];
            rd_str(&r, iface, sizeof(iface));
            uint32_t ver = rd_u32(&r);
            st->globals++;
            if (!strcmp(iface, "wl_compositor")) { st->g_comp = name; st->g_comp_ver = ver; }
            else if (!strcmp(iface, "wl_shm")) { st->g_shm = name; st->g_shm_ver = ver; }
            else if (!strcmp(iface, "wl_seat")) { st->g_seat = name; st->g_seat_ver = ver; }
            else if (!strcmp(iface, "xdg_wm_base")) { st->g_wm = name; st->g_wm_ver = ver; }
            else if (!strcmp(iface, "wl_output")) { st->g_out = name; st->g_out_ver = ver; }
            else if (!strcmp(iface, "wl_data_device_manager")) { st->g_ddm = name; st->g_ddm_ver = ver; }
        }
        break;
    case K_CALLBACK:
        if (op == 0) {
            (void)rd_u32(&r);
            if (obj == 100) st->sync1_done = 1;
            else if (obj == 101) st->sync2_done = 1;
            else if (obj == 15) st->frame_done = 1;
        }
        break;
    case K_SHM:
        if (op == 0) { (void)rd_u32(&r); st->shm_formats++; }
        break;
    case K_SEAT:
        if (op == 0) st->seat_caps = rd_u32(&r);
        else if (op == 1) rd_str(&r, st->seat_name, sizeof(st->seat_name));
        break;
    case K_KEYBOARD:
        if (op == 0) { /* keymap: format, fd (ancillary), size */
            st->keymap_fmt = (int)rd_u32(&r);
            uint32_t size = rd_u32(&r);
            st->keymap_size = (int)size;
            /* the fd came in the ancillary data of this message */
            int fd = st->pending_fd;
            if (fd >= 0) {
                char head[16];
                memset(head, 0, sizeof(head));
                ssize_t n = read(fd, head, sizeof(head) - 1);
                if (n > 0) st->keymap_ok = memcmp(head, "xkb_keymap", 10) == 0;
                close(fd);
                st->pending_fd = -1;
            }
        } else if (op == 1) {
            st->kbd_enter = 1;
        } else if (op == 3) {
            (void)rd_u32(&r); (void)rd_u32(&r);
            uint32_t key = rd_u32(&r), state = rd_u32(&r);
            if (st->nkeys < (int)(sizeof(st->keys) / sizeof(st->keys[0]))) {
                st->keys[st->nkeys].key = key;
                st->keys[st->nkeys].state = state;
                st->nkeys++;
            }
        } else if (op == 4) {
            (void)rd_u32(&r);
            uint32_t dep = rd_u32(&r); (void)rd_u32(&r); (void)rd_u32(&r); (void)rd_u32(&r);
            if (st->nmods < (int)(sizeof(st->mods_dep) / sizeof(st->mods_dep[0])))
                st->mods_dep[st->nmods++] = dep;
        } else if (op == 5) {
            st->repeat_rate = rd_i32(&r);
            st->repeat_delay = rd_i32(&r);
        }
        break;
    case K_POINTER:
        if (op == 0) {
            (void)rd_u32(&r); (void)rd_u32(&r);
            st->ptr_enter_x = rd_fixed(&r);
            st->ptr_enter_y = rd_fixed(&r);
            st->ptr_enter = 1;
        } else if (op == 2) {
            (void)rd_u32(&r);
            st->ptr_motion_x = rd_fixed(&r);
            st->ptr_motion_y = rd_fixed(&r);
            st->ptr_motion = 1;
        } else if (op == 3) {
            (void)rd_u32(&r); (void)rd_u32(&r);
            uint32_t b = rd_u32(&r), state = rd_u32(&r);
            if (b == 0x110) {
                if (state == 1) st->ptr_button_down = 1;
                else st->ptr_button_up = 1;
            }
        } else if (op == 4) {
            (void)rd_u32(&r);
            (void)rd_u32(&r);
            st->ptr_axis_val = rd_fixed(&r);
            st->ptr_axis = 1;
        } else if (op == 5) {
            st->ptr_frames++;
        }
        break;
    case K_XDG_SURF:
        if (op == 0) {
            st->xdg_cfg_serial = rd_u32(&r);
            st->xdg_cfg_count++;
        }
        break;
    case K_XDG_TL:
        if (op == 0) {
            st->tl_cfg_w = rd_i32(&r);
            st->tl_cfg_h = rd_i32(&r);
            rd_array_skip(&r);
            st->tl_cfg_count++;
        }
        break;
    case K_BUFFER:
        if (op == 0) st->release_seen = 1;
        break;
    case K_TOUCH:
        if (op == 0) { /* down(serial, time, surface, id, x, y) */
            (void)rd_u32(&r); (void)rd_u32(&r); (void)rd_u32(&r); (void)rd_i32(&r);
            st->touch_x = rd_fixed(&r);
            st->touch_y = rd_fixed(&r);
            st->touch_down = 1;
        } else if (op == 1) { /* up(serial, time, id) */
            (void)rd_u32(&r); (void)rd_u32(&r); (void)rd_i32(&r);
            st->touch_up = 1;
        } else if (op == 2) { /* motion(time, id, x, y) */
            (void)rd_u32(&r); (void)rd_i32(&r);
            st->touch_x = rd_fixed(&r);
            st->touch_y = rd_fixed(&r);
            st->touch_motion = 1;
        } else if (op == 3) {
            st->touch_frames++;
        }
        break;
    case K_DATA_DEVICE:
        if (op == 0) { /* data_offer(new_id) */
            uint32_t id = rd_u32(&r);
            st->offer_id = id;
            st->data_offer_events++;
            add_obj(st, id, K_DATA_OFFER);
        } else if (op == 5) { /* selection(offer|NULL) */
            st->selection_id = rd_u32(&r);
            st->selections_count++;
        }
        break;
    case K_DATA_OFFER:
        if (op == 0) { /* offer(mime) */
            char m[64];
            rd_str(&r, m, sizeof(m));
            st->mime_offers++;
            if (!strcmp(m, "text/plain;charset=utf-8")) st->have_utf8_offer = 1;
            if (!strcmp(m, "text/plain")) st->have_text_offer = 1;
        }
        break;
    case K_DATA_SOURCE:
        if (op == 1) { /* send(mime, fd) */
            char m[64];
            rd_str(&r, m, sizeof(m));
            int fd = st->pending_fd;
            st->pending_fd = -1;
            if (fd >= 0) {
                const char *txt = "aokwl-selftest-clip";
                size_t len = strlen(txt), off = 0;
                while (off < len) {
                    ssize_t wr = write(fd, txt + off, len - off);
                    if (wr <= 0) break;
                    off += (size_t)wr;
                }
                close(fd);
                st->source_send_seen = 1;
            }
        } else if (op == 2) { /* cancelled */
            st->cancelled_seen = 1;
        }
        break;
    default:
        st->unknown_events++;
        break;
    }
}

/* Pull messages out of a freshly received chunk; pops fds for keymap. */
static void parse_messages(struct selftest *st, struct conn *c) {
    size_t pos = 0;
    while (c->len - pos >= 8) {
        uint32_t obj, hdr;
        memcpy(&obj, c->buf + pos, 4);
        memcpy(&hdr, c->buf + pos + 4, 4);
        uint32_t size = hdr >> 16;
        uint32_t op = hdr & 0xffff;
        if (size < 8 || c->len - pos < size) break;
        /* events that carry an fd: wl_keyboard.keymap, wl_data_source.send */
        int kind = kind_of(st, obj);
        if ((kind == K_KEYBOARD && op == 0) || (kind == K_DATA_SOURCE && op == 1)) {
            st->pending_fd = (c->fd_next < c->nfds) ? c->fds[c->fd_next++] : -1;
        }
        handle_event(st, obj, op, c->buf + pos + 8, size - 8);
        pos += size;
    }
    if (pos > 0) {
        memmove(c->buf, c->buf + pos, c->len - pos);
        c->len -= pos;
    }
}

static int pump_once(struct conn *c, struct selftest *st, int timeout_ms) {
    struct pollfd pf = { c->fd, POLLIN, 0 };
    int pr = poll(&pf, 1, timeout_ms);
    if (pr < 0) return errno == EINTR ? 0 : -1;
    if (pr == 0) return 0;
    if (!(pf.revents & (POLLIN | POLLHUP | POLLERR))) return 0;
    if (c->len >= sizeof(c->buf)) c->len = 0; /* protocol overrun protection */
    struct iovec iov = { c->buf + c->len, sizeof(c->buf) - c->len };
    union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int) * 4)]; } ctl;
    struct msghdr mh;
    memset(&mh, 0, sizeof(mh));
    mh.msg_iov = &iov;
    mh.msg_iovlen = 1;
    mh.msg_control = ctl.b;
    mh.msg_controllen = sizeof(ctl.b);
    ssize_t n = recvmsg(c->fd, &mh, 0);
    if (n <= 0) return -1;
    c->len += (size_t)n;
    for (struct cmsghdr *cm = CMSG_FIRSTHDR(&mh); cm; cm = CMSG_NXTHDR(&mh, cm)) {
        if (cm->cmsg_level != SOL_SOCKET || cm->cmsg_type != SCM_RIGHTS) continue;
        int nf = (int)((cm->cmsg_len - CMSG_LEN(0)) / sizeof(int));
        int fds[4];
        memcpy(fds, CMSG_DATA(cm), sizeof(int) * (size_t)nf);
        for (int i = 0; i < nf; i++) {
            if (c->nfds < (int)(sizeof(c->fds) / sizeof(c->fds[0]))) c->fds[c->nfds++] = fds[i];
            else close(fds[i]);
        }
    }
    parse_messages(st, c);
    return 1;
}

static int wait_until(struct conn *c, struct selftest *st, int timeout_ms, int (*pred)(const struct selftest *)) {
    uint64_t deadline = now_ms() + (uint64_t)timeout_ms;
    for (;;) {
        if (pred(st)) return 1;
        uint64_t now = now_ms();
        if (now >= deadline) return 0;
        int left = (int)(deadline - now);
        int r = pump_once(c, st, left > 50 ? 50 : left);
        if (r < 0) return -1;
    }
}

/* predicates */
static int p_sync1(const struct selftest *s) { return s->sync1_done && s->del100; }
static int p_sync2(const struct selftest *s) { return s->sync2_done; }
static int p_seat(const struct selftest *s) { return s->seat_caps != 0 && s->seat_name[0]; }
static int p_config(const struct selftest *s) { return s->xdg_cfg_count > 0 && s->tl_cfg_count > 0; }
static int p_frame(const struct selftest *s) { return s->frame_done && s->release_seen && s->kbd_enter; }
static int p_input(const struct selftest *s) {
    return s->ptr_enter && s->ptr_motion && s->ptr_button_down && s->ptr_button_up && s->ptr_axis &&
           s->nkeys >= 2 && s->nmods >= 1;
}
static int p_touch(const struct selftest *s) { return s->touch_down && s->touch_motion && s->touch_up; }
static int p_hostclip(const struct selftest *s) {
    return s->data_offer_events >= 1 && s->have_utf8_offer && s->have_text_offer && s->selection_id != 0;
}
static int p_source_send(const struct selftest *s) { return s->source_send_seen; }
static int p_echo(const struct selftest *s) {
    return s->cancelled_seen && s->data_offer_events >= 2 && s->selections_count >= 2 && s->offer_id != 0;
}
static int p_errors(const struct selftest *s) { return s->display_errors > 0; }
static int p_never(const struct selftest *s) { (void)s; return 0; }

/* report builder */
struct rpt { char *buf; size_t cap, off; int fails; };
static void add_line(struct rpt *r, int ok, const char *fmt, ...) {
    if (!ok) r->fails++;
    if (r->off + 4 < r->cap) {
        int n = snprintf(r->buf + r->off, r->cap - r->off, "%s ", ok ? "ok  " : "FAIL");
        if (n > 0) r->off += (size_t)n;
    }
    va_list ap;
    va_start(ap, fmt);
    if (r->off + 4 < r->cap) {
        int n = vsnprintf(r->buf + r->off, r->cap - r->off, fmt, ap);
        if (n > 0) r->off += (size_t)n;
    }
    va_end(ap);
    if (r->off + 2 < r->cap) {
        r->buf[r->off++] = '\n';
        r->buf[r->off] = 0;
    }
}

static void add_skip(struct rpt *r, const char *fmt, ...) {
    if (r->off + 6 < r->cap) {
        int n = snprintf(r->buf + r->off, r->cap - r->off, "skip ");
        if (n > 0) r->off += (size_t)n;
    }
    va_list ap;
    va_start(ap, fmt);
    if (r->off + 4 < r->cap) {
        int n = vsnprintf(r->buf + r->off, r->cap - r->off, fmt, ap);
        if (n > 0) r->off += (size_t)n;
    }
    va_end(ap);
    if (r->off + 2 < r->cap) {
        r->buf[r->off++] = '\n';
        r->buf[r->off] = 0;
    }
}

/* Read up to cap-1 bytes from fd until EOF or timeout_ms; NUL-terminates. */
static ssize_t read_timeout(int fd, char *buf, size_t cap, int timeout_ms) {
    size_t len = 0;
    uint64_t deadline = now_ms() + (uint64_t)timeout_ms;
    for (;;) {
        uint64_t now = now_ms();
        if (now >= deadline) break;
        struct pollfd pf = { fd, POLLIN, 0 };
        int pr = poll(&pf, 1, (int)(deadline - now));
        if (pr <= 0) break;
        ssize_t n = read(fd, buf + len, cap - 1 - len);
        if (n <= 0) break;
        len += (size_t)n;
        if (len >= cap - 1) break;
    }
    buf[len] = 0;
    return (ssize_t)len;
}

/* Receive a clipboard offer's text: wl_data_offer.receive(mime, pipe write end),
 * then read the pipe. Returns bytes read or -1. */
static ssize_t receive_text(struct conn *c, uint32_t offer_id, char *buf, size_t cap) {
    int rp[2];
    if (pipe(rp) != 0) return -1;
    uint8_t p[128];
    size_t n = put_str(p, "text/plain;charset=utf-8");
    if (send_msg(c, offer_id, 1, p, n, rp[1]) != 0) {
        close(rp[0]);
        close(rp[1]);
        return -1;
    }
    close(rp[1]);
    ssize_t got = read_timeout(rp[0], buf, cap, 8000);
    close(rp[0]);
    return got;
}

/* ---- the test -------------------------------------------------------------- */
int awl_selftest_run(const char *socket_path, void (*inject)(void *ctx),
                     void (*fetch_clipboard)(void *ctx), void *ctx, char *report, size_t report_len) {
    struct rpt r = { report, report_len, 0, 0 };
    if (report && report_len) report[0] = 0;

    struct selftest st;
    memset(&st, 0, sizeof(st));
    /* selftest struct stores keymap fd here (declared at end of struct via macro trick avoided) */
    st.pending_fd = -1;

    struct conn c;
    memset(&c, 0, sizeof(c));
    c.fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un sa;
    memset(&sa, 0, sizeof(sa));
    sa.sun_family = AF_UNIX;
    snprintf(sa.sun_path, sizeof(sa.sun_path), "%s", socket_path);
    if (c.fd < 0 || connect(c.fd, (struct sockaddr *)&sa, (socklen_t)sizeof(sa)) != 0) {
        char msg[96];
        snprintf(msg, sizeof(msg), "connect %s: %s", socket_path, strerror(errno));
        add_line(&r, 0, "%s", msg);
        if (c.fd >= 0) close(c.fd);
        return r.fails;
    }
    add_line(&r, 1, "connect %s", socket_path);

    add_obj(&st, 1, K_DISPLAY);
    add_obj(&st, 2, K_REGISTRY);
    add_obj(&st, 100, K_CALLBACK);
    add_obj(&st, 101, K_CALLBACK);
    uint8_t p[256];
    size_t n;

    /* registry + sync */
    n = put_u32(p, 2);
    send_msg(&c, 1, 1, p, n, -1);
    n = put_u32(p, 100);
    send_msg(&c, 1, 0, p, n, -1);
    int w = wait_until(&c, &st, 10000, p_sync1);
    add_line(&r, w == 1, "registry sync done+delete_id (globals=%d)", st.globals);
    add_line(&r, st.g_comp && st.g_shm && st.g_seat && st.g_wm && st.g_ddm,
             "globals: compositor=%u shm=%u seat=%u wm_base=%u data_device_manager=%u",
             st.g_comp, st.g_shm, st.g_seat, st.g_wm, st.g_ddm);
    if (!(st.g_comp && st.g_shm && st.g_seat && st.g_wm && st.g_ddm)) {
        close(c.fd);
        return r.fails;
    }

    /* bind */
    uint32_t comp = 3, shm = 4, seat = 5, wm = 6;
    add_obj(&st, comp, K_COMPOSITOR);
    add_obj(&st, shm, K_SHM);
    add_obj(&st, seat, K_SEAT);
    add_obj(&st, wm, K_XDG_WM);
    n = 0;
    n += put_u32(p + n, st.g_comp); n += put_str(p + n, "wl_compositor"); n += put_u32(p + n, st.g_comp_ver < 4 ? st.g_comp_ver : 4); n += put_u32(p + n, comp);
    send_msg(&c, 2, 0, p, n, -1);
    n = 0;
    n += put_u32(p + n, st.g_shm); n += put_str(p + n, "wl_shm"); n += put_u32(p + n, 1); n += put_u32(p + n, shm);
    send_msg(&c, 2, 0, p, n, -1);
    n = 0;
    n += put_u32(p + n, st.g_seat); n += put_str(p + n, "wl_seat"); n += put_u32(p + n, st.g_seat_ver < 5 ? st.g_seat_ver : 5); n += put_u32(p + n, seat);
    send_msg(&c, 2, 0, p, n, -1);
    n = 0;
    n += put_u32(p + n, st.g_wm); n += put_str(p + n, "xdg_wm_base"); n += put_u32(p + n, 1); n += put_u32(p + n, wm);
    send_msg(&c, 2, 0, p, n, -1);

    /* keyboard + pointer */
    uint32_t kb = 7, ptr = 8;
    add_obj(&st, kb, K_KEYBOARD);
    add_obj(&st, ptr, K_POINTER);
    n = put_u32(p, kb);
    send_msg(&c, seat, 1, p, n, -1);
    n = put_u32(p, ptr);
    send_msg(&c, seat, 0, p, n, -1);
    uint32_t touch = 16, ddm = 17, ddev = 18;
    add_obj(&st, touch, K_TOUCH);
    n = put_u32(p, touch);
    send_msg(&c, seat, 2, p, n, -1); /* wl_seat.get_touch */
    n = 0;
    n += put_u32(p + n, st.g_ddm); n += put_str(p + n, "wl_data_device_manager");
    n += put_u32(p + n, st.g_ddm_ver < 3 ? st.g_ddm_ver : 3); n += put_u32(p + n, ddm);
    send_msg(&c, 2, 0, p, n, -1); /* wl_registry.bind data_device_manager */
    add_obj(&st, ddev, K_DATA_DEVICE);
    n = 0;
    n += put_u32(p + n, ddev); n += put_u32(p + n, seat);
    send_msg(&c, ddm, 1, p, n, -1); /* get_data_device(ddev, seat) */
    w = wait_until(&c, &st, 8000, p_seat);
    add_line(&r, w == 1 && st.seat_caps == 7, "seat capabilities=%u name=%s", st.seat_caps, st.seat_name);
    n = put_u32(p, 101);
    send_msg(&c, 1, 0, p, n, -1);
    w = wait_until(&c, &st, 8000, p_sync2);
    add_line(&r, w == 1, "second sync callback");
    add_line(&r, st.keymap_ok && st.keymap_size > 60000, "keymap via SCM_RIGHTS fd: format=%d size=%d xkb=%d",
             st.keymap_fmt, st.keymap_size, st.keymap_ok);
    add_line(&r, st.shm_formats >= 1, "wl_shm formats=%d", st.shm_formats);
    add_line(&r, st.repeat_rate == 25 && st.repeat_delay == 400, "keyboard repeat_info %d/%d", st.repeat_rate, st.repeat_delay);

    /* xdg-shell handshake */
    uint32_t surf = 10, xs = 11, tl = 12;
    add_obj(&st, surf, K_SURFACE);
    add_obj(&st, xs, K_XDG_SURF);
    add_obj(&st, tl, K_XDG_TL);
    n = put_u32(p, surf);
    send_msg(&c, comp, 0, p, n, -1);
    n = put_u32(p, xs); n += put_u32(p + n, surf);
    send_msg(&c, wm, 2, p, n, -1);
    n = put_u32(p, tl);
    send_msg(&c, xs, 1, p, n, -1);
    n = put_str(p, "aokwl-selftest");
    send_msg(&c, tl, 2, p, n, -1);
    send_msg(&c, surf, 6, NULL, 0, -1); /* initial commit */
    w = wait_until(&c, &st, 10000, p_config);
    add_line(&r, w == 1 && st.tl_cfg_w > 0 && st.tl_cfg_h > 0, "xdg configure: toplevel %dx%d, xdg_surface serial=%u",
             st.tl_cfg_w, st.tl_cfg_h, st.xdg_cfg_serial);
    n = put_u32(p, st.xdg_cfg_serial);
    send_msg(&c, xs, 4, p, n, -1); /* ack_configure */

    /* shm buffer: 64x48 ARGB8888 in an unlinked temp file */
    int sfd = -1;
    uint8_t *pixels = NULL;
    size_t bytes = (size_t)SELFTEST_W * SELFTEST_H * 4;
    const char *fixed = getenv("AOKWL_SELFTEST_SHM_FILE"); /* test hook: fixed path */
    if (fixed && *fixed) {
        sfd = open(fixed, O_RDWR | O_CREAT | O_TRUNC, 0600);
    } else {
        const char *tmp = getenv("TMPDIR");
        if (!tmp || !*tmp) tmp = "/tmp";
        char tpath[256];
        snprintf(tpath, sizeof(tpath), "%s/aokwl-selftest-XXXXXX", tmp);
        sfd = mkstemp(tpath);
        if (sfd >= 0) unlink(tpath);
    }
    if (sfd < 0 || ftruncate(sfd, (off_t)bytes) != 0) {
        add_line(&r, 0, "shm temp file: %s", strerror(errno));
        if (sfd >= 0) close(sfd);
        close(c.fd);
        return r.fails;
    }
    pixels = malloc(bytes);
    if (pixels) {
        for (int y = 0; y < SELFTEST_H; y++) {
            for (int x = 0; x < SELFTEST_W; x++) {
                uint32_t v = (x < SELFTEST_W / 2) ? 0xFFFF0000u : 0xFF00FF00u;
                memcpy(pixels + ((size_t)y * SELFTEST_W + x) * 4, &v, 4);
            }
        }
        if (pwrite(sfd, pixels, bytes, 0) != (ssize_t)bytes) { /* ignore */ }
        free(pixels);
    }
    lseek(sfd, 0, SEEK_SET);

    uint32_t pool = 13, buffer = 14, fcb = 15;
    add_obj(&st, pool, K_SHM_POOL);
    add_obj(&st, buffer, K_BUFFER);
    add_obj(&st, fcb, K_CALLBACK);
    n = put_u32(p, pool); n += put_i32(p + n, (int32_t)bytes);
    send_msg(&c, shm, 0, p, n, sfd); /* create_pool with the fd attached */
    close(sfd);
    n = 0;
    n += put_u32(p + n, buffer); n += put_i32(p + n, 0); n += put_i32(p + n, SELFTEST_W); n += put_i32(p + n, SELFTEST_H);
    n += put_i32(p + n, SELFTEST_W * 4); n += put_u32(p + n, 0 /* ARGB8888 */);
    send_msg(&c, pool, 0, p, n, -1);
    n = 0; n += put_u32(p + n, buffer); n += put_i32(p + n, 0); n += put_i32(p + n, 0);
    send_msg(&c, surf, 1, p, n, -1); /* attach */
    n = 0; n += put_i32(p + n, 0); n += put_i32(p + n, 0); n += put_i32(p + n, SELFTEST_W); n += put_i32(p + n, SELFTEST_H);
    send_msg(&c, surf, 2, p, n, -1); /* damage */
    n = put_u32(p, fcb);
    send_msg(&c, surf, 3, p, n, -1); /* frame callback */
    send_msg(&c, surf, 6, NULL, 0, -1); /* commit the frame */
    w = wait_until(&c, &st, 10000, p_frame);
    add_line(&r, st.release_seen && st.frame_done, "frame committed: wl_buffer.release=%d frame-callback=%d", st.release_seen, st.frame_done);
    add_line(&r, st.kbd_enter, "keyboard enter on mapped toplevel=%d", st.kbd_enter);

    /* let the caller inject pointer/keyboard input through the host */
    if (inject) inject(ctx);
    w = wait_until(&c, &st, 10000, p_input);
    add_line(&r, st.ptr_enter && st.ptr_motion, "pointer enter (%.2f,%.2f) motion (%.2f,%.2f)",
             st.ptr_enter_x, st.ptr_enter_y, st.ptr_motion_x, st.ptr_motion_y);
    add_line(&r, st.ptr_button_down && st.ptr_button_up, "pointer button 272 press=%d release=%d",
             st.ptr_button_down, st.ptr_button_up);
    add_line(&r, st.ptr_axis, "pointer axis value=%.2f", st.ptr_axis_val);
    int key_press = 0, key_release = 0;
    for (int i = 0; i < st.nkeys; i++) {
        if (st.keys[i].key == 30 && st.keys[i].state == 1) key_press = 1;
        if (st.keys[i].key == 30 && st.keys[i].state == 0) key_release = 1;
    }
    add_line(&r, key_press && key_release, "keyboard key 30 press=%d release=%d", key_press, key_release);
    add_line(&r, st.nmods >= 1, "keyboard modifiers events=%d", st.nmods);
    add_line(&r, st.ptr_frames >= 1, "pointer frame events=%d", st.ptr_frames);

    /* wl_touch from the same injected sequence */
    w = wait_until(&c, &st, 8000, p_touch);
    add_line(&r, st.touch_down && st.touch_motion && st.touch_up,
             "touch down/motion/up id=1 (%.2f,%.2f) frames=%d", st.touch_x, st.touch_y, st.touch_frames);

    /* clipboard: the host set a known text before the test; the data device
     * got its offer when it was created */
    w = wait_until(&c, &st, 6000, p_hostclip);
    add_line(&r, st.data_offer_events >= 1 && st.have_utf8_offer && st.have_text_offer &&
                   st.selection_id != 0,
             "host clipboard offered: data_offers=%d mime-offers=%d selection=%u",
             st.data_offer_events, st.mime_offers, st.selection_id);

    if (getenv("AOKWL_SELFTEST_NO_FD") && *getenv("AOKWL_SELFTEST_NO_FD")) {
        add_skip(&r, "clipboard receive/fetch round-trip (AOKWL_SELFTEST_NO_FD: this kernel drops SCM_RIGHTS)");
    } else {
        /* 1. receive the host's text from its clipboard source */
        char text[128];
        ssize_t got = receive_text(&c, st.offer_id, text, sizeof(text));
        add_line(&r, got > 0 && strcmp(text, "aokwl-self-test") == 0,
                 "receive host clipboard text: \"%s\" (%zd bytes)", got > 0 ? text : "", got);

        /* 2. the client becomes the selection owner, the host fetches it */
        uint32_t dsrc = 19;
        add_obj(&st, dsrc, K_DATA_SOURCE);
        n = put_u32(p, dsrc);
        send_msg(&c, ddm, 0, p, n, -1);                    /* create_data_source */
        n = put_str(p, "text/plain;charset=utf-8");
        send_msg(&c, dsrc, 0, p, n, -1);                   /* offer */
        n = 0;
        n += put_u32(p + n, dsrc); n += put_u32(p + n, 0);
        send_msg(&c, ddev, 1, p, n, -1);                   /* set_selection */
        if (fetch_clipboard) fetch_clipboard(ctx);
        w = wait_until(&c, &st, 10000, p_source_send);
        add_line(&r, st.source_send_seen, "client selection: host fetch arrived as wl_data_source.send, text written");

        /* 3. the host echoes the text as its clipboard: cancel + new offer + selection */
        w = wait_until(&c, &st, 12000, p_echo);
        add_line(&r, st.cancelled_seen && st.data_offer_events >= 2 && st.selections_count >= 2,
                 "echo: cancelled=%d data_offers=%d selections=%d", st.cancelled_seen,
                 st.data_offer_events, st.selections_count);
        char text2[128];
        ssize_t got2 = receive_text(&c, st.offer_id, text2, sizeof(text2));
        add_line(&r, got2 > 0 && strcmp(text2, "aokwl-selftest-clip") == 0,
                 "receive echoed clipboard text: \"%s\" (%zd bytes)", got2 > 0 ? text2 : "", got2);
    }

    add_line(&r, st.display_errors == 0, "no wl_display.error during the run (errors=%d%s%s)", st.display_errors,
             st.display_errors ? ": " : "", st.display_errors ? st.display_error_msg : "");
    add_line(&r, st.unknown_events == 0, "no unknown events=%d", st.unknown_events);
    (void)w; (void)p_errors; (void)p_never;

    /* teardown: destroy objects and close */
    n = put_u32(p, buffer);
    send_msg(&c, buffer, 0, p, n, -1);
    send_msg(&c, surf, 0, NULL, 0, -1);
    close(c.fd);
    for (int i = c.fd_next; i < c.nfds; i++) close(c.fds[i]);
    return r.fails;
}
