/* gen-keymap.c — print an xkb keymap (text v1) for the embedded US layout.
 * Build: cc gen-keymap.c $(pkg-config --cflags --libs xkbcommon) */
#include <stdio.h>
#include <stdlib.h>
#include <xkbcommon/xkbcommon.h>
int main(void) {
    struct xkb_context *ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    if (!ctx) return 1;
    struct xkb_rule_names names = { .rules = "evdev", .model = "pc105", .layout = "us", .variant = "", .options = "" };
    struct xkb_keymap *km = xkb_keymap_new_from_names(ctx, &names, XKB_KEYMAP_COMPILE_NO_FLAGS);
    if (!km) return 1;
    char *s = xkb_keymap_get_as_string(km, XKB_KEYMAP_FORMAT_TEXT_V1);
    if (!s) return 1;
    fputs(s, stdout);
    free(s); xkb_keymap_unref(km); xkb_context_unref(ctx);
    return 0;
}
