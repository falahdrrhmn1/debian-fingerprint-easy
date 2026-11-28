// debian-fingerprint-easy: LD_PRELOAD shim for xfce4-screensaver-dialog.
// The dialog shows a "busy" cursor for as long as PAM is running, which with
// pam_fprintd first in the stack means "the whole time you are on the lock screen".
// Replace that busy cursor with the normal pointer.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <gdk/gdk.h>

GdkCursor *gdk_cursor_new_for_display(GdkDisplay *display, GdkCursorType type) {
    static GdkCursor *(*real)(GdkDisplay *, GdkCursorType) = NULL;
    if (!real) real = dlsym(RTLD_NEXT, "gdk_cursor_new_for_display");
    if (type == GDK_WATCH) type = GDK_LEFT_PTR;
    return real(display, type);
}
