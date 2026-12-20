#define _POSIX_C_SOURCE 200809L
#include "aokwl/aokwl.h"
#include "AWLSelfTest.h"
#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

static aokwl_server *g_s;
static int g_injected;
static void on_present(void *ctx, const aokwl_frame *f) {
    (void)ctx; (void)f;
    if (g_injected) return;
    g_injected = 1;
    aokwl_server_pointer_motion(g_s, 24.0, 18.0);
    aokwl_server_pointer_motion(g_s, 25.5, 19.5);
    aokwl_server_pointer_button(g_s, 0x110, 1);
    aokwl_server_pointer_button(g_s, 0x110, 0);
    aokwl_server_pointer_axis(g_s, 0, 1.0);
    aokwl_server_keyboard_key(g_s, 42, 1);
    aokwl_server_keyboard_key(g_s, 30, 1);
    aokwl_server_keyboard_key(g_s, 30, 0);
    aokwl_server_keyboard_key(g_s, 42, 0);
}
static char g_report[4096];
static int g_fails = -1;
static char g_sock[128];
static void *thread_main(void *p) {
    (void)p;
    g_fails = awl_selftest_run(g_sock, NULL, NULL, g_report, sizeof(g_report));
    return NULL;
}
int main(int argc, char **argv) {
    snprintf(g_sock, sizeof(g_sock), "%s", argc > 1 ? argv[1] : "/tmp/aokwl-selftest.sock");
    int noserver = argc > 2 && !strcmp(argv[2], "noserver"); /* no socket: connect must fail */
    if (!noserver) {
        g_s = aokwl_server_create(320, 240);
        aokwl_backend be = { .ctx = NULL, .present = on_present, .resized = NULL };
        aokwl_server_set_backend(g_s, &be);
        if (aokwl_server_listen(g_s, g_sock) != 0) { printf("listen: %s\n", aokwl_server_error(g_s)); return 1; }
    }
    pthread_t t; pthread_create(&t, NULL, thread_main, NULL);
    if (!noserver) {
        int saw = 0;
        for (int i = 0; i < 1500; i++) {
            aokwl_server_step(g_s, 10);
            if (aokwl_server_client_count(g_s) > 0) saw = 1;
            if (g_fails >= 0 && saw && aokwl_server_client_count(g_s) == 0) break;
            if (g_fails >= 0 && i > 30) { for (int k=0;k<20;k++) aokwl_server_step(g_s,10); break; }
            struct timespec ts = {0, 10000000}; nanosleep(&ts, NULL);
        }
    }
    pthread_join(t, NULL);
    printf("--- report (fails=%d) ---\n%s", g_fails, g_report);
    if (g_s) aokwl_server_destroy(g_s);
    return g_fails == 0 ? 0 : 1;
}
