/* aokwl_test_server.c — runs the AOKWayland core with a file backend.
 *
 *   aokwl_test_server --socket PATH --size WxH [--frame-out PREFIX]
 *                     [--inject] [--resize WxH] [--timeout SECONDS] [--linger]
 *
 * Present() writes frame-<serial>.ppm next to PREFIX. With --inject the first
 * presented frame triggers a scripted pointer/keyboard sequence; --resize
 * resizes the output right after it. Runs until the last client leaves (or
 * the timeout), and prints one line per lifecycle event for the test script. */
#define _POSIX_C_SOURCE 200809L

#include "aokwl/aokwl.h"

#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static aokwl_server *g_srv;
static volatile sig_atomic_t g_stop;
static const char *g_frame_out;
static int g_inject, g_did_inject;
static int g_resize_w, g_resize_h, g_did_resize;
static int g_resize_after = 1;
static int g_present_count;
static int g_linger;

static void on_signal(int sig) {
    (void) sig;
    g_stop = 1;
    if (g_srv) aokwl_server_stop(g_srv);
}

static void write_ppm(const char *prefix, const aokwl_frame *fr) {
    char path[512];
    snprintf(path, sizeof(path), "%s.%u.ppm", prefix, fr->serial);
    FILE *f = fopen(path, "wb");
    if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", fr->width, fr->height);
    for (int y = 0; y < fr->height; y++) {
        const uint32_t *row = fr->pixels + (size_t)y * (size_t)fr->stride;
        for (int x = 0; x < fr->width; x++) {
            uint32_t p = row[x];
            unsigned char rgb[3] = {(unsigned char)((p >> 16) & 255),
                                    (unsigned char)((p >> 8) & 255),
                                    (unsigned char)(p & 255)};
            fwrite(rgb, 1, 3, f);
        }
    }
    fclose(f);
    printf("FRAME %u %dx%d %s\n", fr->serial, fr->width, fr->height, path);
    fflush(stdout);
}

static void on_present(void *ctx, const aokwl_frame *fr) {
    (void) ctx;
    g_present_count++;
    if (g_frame_out) write_ppm(g_frame_out, fr);
    if (!g_did_inject) {
        g_did_inject = 1;
        if (g_inject) {
            aokwl_server_pointer_motion(g_srv, 40.0, 30.0);
            aokwl_server_pointer_motion(g_srv, 41.5, 31.5);
            aokwl_server_pointer_button(g_srv, 0x110, 1);
            aokwl_server_pointer_button(g_srv, 0x110, 0);
            aokwl_server_pointer_axis(g_srv, 0, 1.0);
            aokwl_server_keyboard_key(g_srv, 42, 1); /* LEFTSHIFT */
            aokwl_server_keyboard_key(g_srv, 30, 1); /* KEY_A */
            aokwl_server_keyboard_key(g_srv, 30, 0);
            aokwl_server_keyboard_key(g_srv, 42, 0);
            aokwl_server_touch_down(g_srv, 1, 30.0, 40.0);
            aokwl_server_touch_motion(g_srv, 1, 31.5, 41.5);
            aokwl_server_touch_up(g_srv, 1);
            printf("CLIPBOARD-SET %d\n", aokwl_server_set_clipboard_text(g_srv, "from host"));
            fflush(stdout);
        }
        if (g_resize_w > 0 && g_present_count >= g_resize_after) {
            g_did_resize = 1;
            printf("RESIZE %d %d\n", g_resize_w, g_resize_h);
            fflush(stdout);
            aokwl_server_resize(g_srv, g_resize_w, g_resize_h);
        }
    }
}

static void on_resized(void *ctx, int w, int h) {
    (void) ctx;
    printf("RESIZED %d %d\n", w, h);
    fflush(stdout);
}

/* Commands on stdin (one per line), for tests that drive input at chosen
 * moments:  motion X Y    button CODE STATE    key CODE STATE    touch ID X Y STATE */
static void poll_stdin(void) {
    static char buf[512];
    static size_t len;
    struct pollfd pf = {0, POLLIN, 0};
    if (poll(&pf, 1, 0) <= 0) return;
    ssize_t n = read(0, buf + len, sizeof(buf) - 1 - len);
    if (n <= 0) return;
    len += (size_t)n;
    buf[len] = 0;
    char *nl;
    while ((nl = strchr(buf, '\n'))) {
        *nl = 0;
        double a, b;
        unsigned code;
        int st;
        if (sscanf(buf, "motion %lf %lf", &a, &b) == 2) {
            aokwl_server_pointer_motion(g_srv, a, b);
        } else if (sscanf(buf, "button %u %d", &code, &st) == 2) {
            aokwl_server_pointer_button(g_srv, code, st);
        } else if (sscanf(buf, "key %u %d", &code, &st) == 2) {
            aokwl_server_keyboard_key(g_srv, code, st);
        } else if (sscanf(buf, "touch %d %lf %lf %d", &st, &a, &b, &code) == 4) {
            if (code == 0) aokwl_server_touch_down(g_srv, st, a, b);
            else if (code == 1) aokwl_server_touch_motion(g_srv, st, a, b);
            else aokwl_server_touch_up(g_srv, st);
        }
        size_t used = (size_t)(nl + 1 - buf);
        memmove(buf, nl + 1, len - used);
        len -= used;
        buf[len] = 0;
    }
}

int main(int argc, char **argv) {
    const char *sock = NULL;
    int w = 320, h = 240, timeout_s = 10;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--socket") && i + 1 < argc) sock = argv[++i];
        else if (!strcmp(argv[i], "--size") && i + 1 < argc) sscanf(argv[++i], "%dx%d", &w, &h);
        else if (!strcmp(argv[i], "--frame-out") && i + 1 < argc) g_frame_out = argv[++i];
        else if (!strcmp(argv[i], "--inject")) g_inject = 1;
        else if (!strcmp(argv[i], "--resize") && i + 1 < argc) sscanf(argv[++i], "%dx%d", &g_resize_w, &g_resize_h);
        else if (!strcmp(argv[i], "--resize-after") && i + 1 < argc) g_resize_after = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--timeout") && i + 1 < argc) timeout_s = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--linger")) g_linger = 1;
        else {
            fprintf(stderr, "unknown argument: %s\n", argv[i]);
            return 2;
        }
    }
    if (!sock) {
        fprintf(stderr, "usage: aokwl_test_server --socket PATH [--size WxH] [--frame-out PREFIX] [--inject] [--resize WxH]\n");
        return 2;
    }
    g_srv = aokwl_server_create(w, h);
    if (!g_srv) {
        fprintf(stderr, "create failed\n");
        return 1;
    }
    aokwl_backend be = {.ctx = NULL, .present = on_present, .resized = on_resized};
    aokwl_server_set_backend(g_srv, &be);
    if (aokwl_server_listen(g_srv, sock) != 0) {
        fprintf(stderr, "listen: %s\n", aokwl_server_error(g_srv));
        return 1;
    }
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);
    {
        size_t kl = 0;
        const char *km = aokwl_server_keymap(&kl);
        char head[24];
        size_t i = 0;
        for (; i < kl && i < sizeof(head) - 1 && km[i] != '\n'; i++) head[i] = km[i];
        head[i] = '\0';
        printf("KEYMAP size=%zu head=%s\n", kl, head);
    }
    printf("READY %s %dx%d\n", sock, w, h);
    fflush(stdout);

    time_t start = time(NULL);
    int saw_client = 0;
    while (!g_stop) {
        poll_stdin();
        int r = aokwl_server_step(g_srv, 20);
        if (r < 0) break;
        int n = aokwl_server_client_count(g_srv);
        if (n > 0) saw_client = 1;
        if (saw_client && n == 0 && !g_linger) break;
        if (time(NULL) - start > timeout_s) {
            printf("TIMEOUT\n");
            break;
        }
    }
    printf("DONE clients=%d frames=%d injected=%d resized=%d\n", aokwl_server_client_count(g_srv),
           g_present_count, g_did_inject, g_did_resize);
    fflush(stdout);
    aokwl_server_destroy(g_srv);
    return 0;
}
