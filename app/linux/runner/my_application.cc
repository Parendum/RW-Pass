#include "my_application.h"
#include "platform_bridge.h"
#include "desktop_bridge.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  RwDesktop* desktop;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Desktop identifiers may be colon-separated (for example ubuntu:GNOME).
static gboolean desktop_session_has(const gchar* desktop) {
  const gchar* variables[] = {"XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP", "DESKTOP_SESSION"};
  for (const gchar* variable : variables) {
    const gchar* value = g_getenv(variable);
    if (!value) continue;
    gchar** names = g_strsplit_set(value, ":;", -1);
    gboolean found = FALSE;
    for (gchar** name = names; *name; ++name) {
      if (g_ascii_strcasecmp(g_strstrip(*name), desktop) == 0) {found = TRUE; break;}
    }
    g_strfreev(names);
    if (found) return TRUE;
  }
  return FALSE;
}

static gboolean kde_desktop() {
  return desktop_session_has("KDE") || desktop_session_has("plasma") ||
      desktop_session_has("plasmawayland") ||
      g_strcmp0(g_getenv("KDE_FULL_SESSION"), "true") == 0;
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  if (self->desktop) {rw_desktop_show(self->desktop); return;}
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_icon_name(window, APPLICATION_ID);
  // X11 accepts window pixels directly; Wayland resolves APPLICATION_ID through
  // the matching desktop entry installed by install-linux-desktop.py.
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  if (executable) {
    g_autofree gchar* directory = g_path_get_dirname(executable);
    g_autofree gchar* icon =
        g_build_filename(directory, "data", "icons", "rw-pass.png", nullptr);
    if (g_file_test(icon, G_FILE_TEST_IS_REGULAR))
      gtk_window_set_icon_from_file(window, icon, nullptr);
  }

  // GNOME uses its customary header bar. KDE gets its standard compositor
  // decorations (or GTK's ordinary fallback), including on Wayland; Wayland
  // alone is not a reason to add an oversized custom GtkHeaderBar.
  const gboolean kde = kde_desktop();
  gboolean use_header_bar = !kde && desktop_session_has("GNOME");
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (!kde && GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    use_header_bar = g_strcmp0(wm_name, "GNOME Shell") == 0;
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    gtk_widget_show(GTK_WIDGET(header_bar));
    gtk_header_bar_set_title(header_bar, "RW Pass");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));
  } else {
    gtk_window_set_title(window, "RW Pass");
  }

  gtk_window_set_default_size(window, 1280, 720);
  gtk_widget_show(GTK_WIDGET(window));

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  // Register before the view is realized. FlView installs its own delete-event
  // handler during realization, consumes the event and asks Dart to exit. Our
  // tray/graceful-quit handler must receive the close request first.
  fl_register_plugins(FL_PLUGIN_REGISTRY(view));
  rw_platform_register(fl_engine_get_binary_messenger(fl_view_get_engine(view)));
  self->desktop = rw_desktop_register(window, fl_engine_get_binary_messenger(fl_view_get_engine(view)));

  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application, gchar*** arguments, int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
     g_warning("Failed to register: %s", error->message);
     *exit_status = 1;
     return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  //MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  rw_desktop_free(self->desktop); self->desktop = nullptr;
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line = my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set before GtkApplication initializes GTK. This preference is process-local
  // and respects an explicit GTK_CSD override supplied by the user.
  if (kde_desktop()) g_setenv("GTK_CSD", "0", FALSE);
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);
  g_set_application_name("RW Pass");
  gtk_window_set_default_icon_name(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID,
                                     "flags", G_APPLICATION_NON_UNIQUE,
                                     nullptr));
}
