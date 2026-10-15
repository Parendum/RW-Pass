#ifndef RW_PASS_DESKTOP_BRIDGE_H_
#define RW_PASS_DESKTOP_BRIDGE_H_
#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>
struct RwDesktop;
RwDesktop *rw_desktop_register(GtkWindow *window, FlBinaryMessenger *messenger);
void rw_desktop_free(RwDesktop *desktop);
void rw_desktop_show(RwDesktop *desktop);
#endif
