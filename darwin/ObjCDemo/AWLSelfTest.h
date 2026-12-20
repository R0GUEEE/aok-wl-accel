/* AWLSelfTest.h — loopback Wayland wire-protocol client for the demo app.
 *
 * Connects to the AWLHost's unix socket (same process, different thread),
 * walks the whole protocol (registry, bind, seat/keyboard/pointer, xdg-shell
 * configure/ack, wl_shm buffer with an fd passed via SCM_RIGHTS, attach,
 * frame callback, commit) and checks the events that come back, including
 * pointer/keyboard input injected through `inject`.
 *
 * Also covered: wl_touch events from the injected touch sequence, the host
 * clipboard source (a known text set by the app before the test: its offer
 * events, then a receive round-trip), and a client selection that the host
 * fetches and echoes back (receive round-trip both ways). The fd-carrying
 * clipboard round-trips are skipped when AOKWL_SELFTEST_NO_FD is set (test
 * environments whose kernels drop SCM_RIGHTS).
 *
 * The host must be stepping (its display link) while this runs: call from a
 * background thread; `inject` is called on that thread once the frame has
 * been committed and should schedule the input on the host's thread;
 * `fetch_clipboard` is called after the test client made its own selection
 * and the host should fetch it and then echo it back as its clipboard.
 */
#ifndef AWL_SELF_TEST_H
#define AWL_SELF_TEST_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Returns the number of failed checks (0 = all passed). report receives a
 * multi-line text report (NUL-terminated, truncated to report_len). */
int awl_selftest_run(const char *socket_path,
                     void (*inject)(void *ctx),
                     void (*fetch_clipboard)(void *ctx), void *ctx,
                     char *report, size_t report_len);

#ifdef __cplusplus
}
#endif

#endif /* AWL_SELF_TEST_H */
