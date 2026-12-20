/* selftest_harness.c — runs the demo's AWLSelfTest client against the core on
 * Linux, in a thread, while the main thread steps the server (the equivalent
 * of the app's display link). The host side of the self-test: a known
 * clipboard text before the client connects, pointer/keyboard/touch injection
 * on the first presented frame, and — on the client's request — fetching the
 * client's selection and echoing it back as the host's clipboard.
 *
 *   selftest_harness SOCKET [noserver]
 */
#define _POSIX_C_SOURCE 200809L
#include "aokwl/aokwl.h"
#include "AWLSelfTest.h"
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static aokwl_server *g_s;
static int g_injected;
static volatile int g_fetch_request;  /* set by the client thread from fetch_clipboard() */
static int g_fetch_done, g_echo_done;
static char g_report[4096];
static int g_fails = -1;
static char g_sock[128];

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
    aokwl_server_touch_down(g_s, 1, 32.0, 42.0);
    aokwl_server_touch_motion(g_s, 1, 33.5, 43.5);
    aokwl_server_touch_up(g_s, 1);
}

/* called on the client thread when the test client made its own selection */
static void fetch_from_client(void *ctx) {
    (void)ctx;
    g_fetch_request = 1;
}

static void *thread_main(void *p) {
    (void)p;
    g_fails = awl_selftest_run(g_sock, NULL, fetch_from_client, NULL, g_report, sizeof(g_report));
    return NULL;
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN); /* a closed client socket must not kill the server process */
    snprintf(g_sock, sizeof(g_sock), "%s", argc > 1 ? argv[1] : "/tmp/aokwl-selftest.sock");
    int noserver = argc > 2 && !strcmp(argv[2], "noserver"); /* no socket: connect must fail */
    if (!noserver) {
        g_s = aokwl_server_create(320, 240);
        aokwl_backend be = { .ctx = NULL, .present = on_present, .resized = NULL };
        aokwl_server_set_backend(g_s, &be);
        if (aokwl_server_listen(g_s, g_sock) != 0) {
            printf("listen: %s\n", aokwl_server_error(g_s));
            return 1;
        }
        /* the host clipboard text the self-test expects to receive */
        aokwl_server_set_clipboard_text(g_s, "aokwl-self-test");
    }
    pthread_t t;
    pthread_create(&t, NULL, thread_main, NULL);
    if (!noserver) {
        int saw = 0;
        for (int i = 0; i < 2000; i++) {
            aokwl_server_step(g_s, 10);
            if (aokwl_server_client_count(g_s) > 0) saw = 1;
            /* host side of the clipboard round-trip */
            if (g_fetch_request && !g_fetch_done) {
                g_fetch_done = 1;
                (void)aokwl_server_fetch_clipboard(g_s);
            }
            if (g_fetch_done && !g_echo_done) {
                size_t len = 0;
                const char *t = aokwl_server_get_clipboard_text(g_s, &len);
                if (t && len == strlen("aokwl-selftest-clip") &&
                    memcmp(t, "aokwl-selftest-clip", len) == 0) {
                    g_echo_done = 1;
                    aokwl_server_set_clipboard_text(g_s, "aokwl-selftest-clip");
                }
            }
            if (g_fails >= 0 && saw && aokwl_server_client_count(g_s) == 0) break;
            if (g_fails >= 0 && i > 60) {
                for (int k = 0; k < 20; k++) aokwl_server_step(g_s, 10);
                break;
            }
            struct timespec ts = {0, 10000000};
            nanosleep(&ts, NULL);
        }
    }
    pthread_join(t, NULL);
    printf("--- report (fails=%d) ---\n%s", g_fails, g_report);
    if (g_s) aokwl_server_destroy(g_s);
    return g_fails == 0 ? 0 : 1;
}
