#include "desktop_bridge.h"
#include "rw_pass_tray_icon.h"
#include <cstring>
#include <gio/gio.h>
#include <vector>

// GtkStatusIcon is only the classic XEmbed fallback; KDE/Wayland uses SNI.
G_GNUC_BEGIN_IGNORE_DEPRECATIONS
namespace {
constexpr const char *kWatcher = "org.kde.StatusNotifierWatcher";
constexpr const char *kItem = "/StatusNotifierItem";
constexpr const char *kMenu = "/RWPassMenu";
constexpr const char *kItemInterface = "org.kde.StatusNotifierItem";
constexpr const char *kMenuInterface = "com.canonical.dbusmenu";
constexpr const char *kXml = R"XML(<node>
<interface name="org.kde.StatusNotifierItem">
<property name="Category" type="s" access="read"/><property name="Id" type="s" access="read"/>
<property name="Title" type="s" access="read"/><property name="Status" type="s" access="read"/>
<property name="WindowId" type="i" access="read"/><property name="IconName" type="s" access="read"/>
<property name="IconPixmap" type="a(iiay)" access="read"/><property name="IconThemePath" type="s" access="read"/>
<property name="OverlayIconName" type="s" access="read"/><property name="OverlayIconPixmap" type="a(iiay)" access="read"/>
<property name="AttentionIconName" type="s" access="read"/><property name="AttentionIconPixmap" type="a(iiay)" access="read"/>
<property name="AttentionMovieName" type="s" access="read"/><property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
<property name="Menu" type="o" access="read"/><property name="ItemIsMenu" type="b" access="read"/>
<method name="Activate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
<method name="SecondaryActivate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
<method name="ContextMenu"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
<method name="Scroll"><arg type="i" direction="in"/><arg type="s" direction="in"/></method>
<method name="ProvideXdgActivationToken"><arg type="s" direction="in"/></method>
<signal name="NewStatus"><arg type="s"/></signal><signal name="NewIcon"/>
</interface>
<interface name="com.canonical.dbusmenu">
<property name="Version" type="u" access="read"/><property name="TextDirection" type="s" access="read"/>
<property name="Status" type="s" access="read"/><property name="IconThemePath" type="as" access="read"/>
<method name="GetLayout"><arg type="i" direction="in"/><arg type="i" direction="in"/><arg type="as" direction="in"/><arg type="u" direction="out"/><arg type="(ia{sv}av)" direction="out"/></method>
<method name="GetGroupProperties"><arg type="ai" direction="in"/><arg type="as" direction="in"/><arg type="a(ia{sv})" direction="out"/></method>
<method name="GetProperty"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
<method name="Event"><arg type="i" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="in"/><arg type="u" direction="in"/></method>
<method name="EventGroup"><arg type="a(isvu)" direction="in"/><arg type="ai" direction="out"/></method>
<method name="AboutToShow"><arg type="i" direction="in"/><arg type="b" direction="out"/></method>
<method name="AboutToShowGroup"><arg type="ai" direction="in"/><arg type="ai" direction="out"/><arg type="ai" direction="out"/></method>
<signal name="LayoutUpdated"><arg type="u"/><arg type="i"/></signal>
</interface></node>)XML";
} // namespace
struct RwDesktop {
  int references = 1;
  GtkWindow *window = nullptr;
  FlMethodChannel *channel = nullptr;
  GtkStatusIcon *fallback = nullptr;
  GtkWidget *menu = nullptr;
  GDBusConnection *bus = nullptr;
  GCancellable *cancel = g_cancellable_new();
  guint watch = 0, item_registration = 0, menu_registration = 0, signal = 0;
  guint watcher_epoch = 0, host_query = 0;
  bool quit_pending = false;
  bool enabled = true, registered = false, host = false, disposed = false;
};
namespace {
RwDesktop *retain(RwDesktop *self) {
  ++self->references;
  return self;
}
void release(RwDesktop *self) {
  if (--self->references == 0) {
    g_object_unref(self->cancel);
    delete self;
  }
}
bool tray_available(RwDesktop *self) {
  return self->enabled &&
         ((self->registered && self->host) ||
          (self->fallback && gtk_status_icon_is_embedded(self->fallback)));
}
void update_tray(RwDesktop *self) {
  if (self->fallback)
    gtk_status_icon_set_visible(
        self->fallback, self->enabled && !(self->registered && self->host));
  // Losing the panel must never strand a hidden password-manager window.
  if (!self->disposed && self->window && !tray_available(self) &&
      !gtk_widget_get_visible(GTK_WIDGET(self->window)))
    rw_desktop_show(self);
}
void request_event(RwDesktop *self, const char *event) {
  if (!strcmp(event, "quit"))
    rw_desktop_show(self);
  if (!self->channel)
    return;
  if (!strcmp(event, "quit")) {
    if (self->quit_pending)
      return;
    self->quit_pending = true;
    fl_method_channel_invoke_method(
        self->channel, event, nullptr, self->cancel,
        [](GObject *object, GAsyncResult *result, gpointer data) {
          auto *desktop = static_cast<RwDesktop *>(data);
          g_autoptr(FlMethodResponse) response =
              fl_method_channel_invoke_method_finish(FL_METHOD_CHANNEL(object),
                                                     result, nullptr);
          desktop->quit_pending = false;
          release(desktop);
        },
        retain(self));
  } else
    fl_method_channel_invoke_method(self->channel, event, nullptr, nullptr,
                                    nullptr, nullptr);
}
void menu_action(RwDesktop *self, int id) {
  if (id == 1)
    rw_desktop_show(self);
  if (id == 2)
    request_event(self, "lock");
  if (id == 3)
    request_event(self, "quit");
}
const char *label(int id) {
  switch (id) {
  case 1:
    return "Show RW Pass";
  case 2:
    return "Lock";
  case 3:
    return "Quit";
  default:
    return "";
  }
}
GVariant *menu_properties(int id) {
  GVariantBuilder props;
  g_variant_builder_init(&props, G_VARIANT_TYPE("a{sv}"));
  g_variant_builder_add(&props, "{sv}", "label",
                        g_variant_new_string(label(id)));
  g_variant_builder_add(&props, "{sv}", "enabled", g_variant_new_boolean(TRUE));
  g_variant_builder_add(&props, "{sv}", "visible", g_variant_new_boolean(TRUE));
  if (id == 0)
    g_variant_builder_add(&props, "{sv}", "children-display",
                          g_variant_new_string("submenu"));
  return g_variant_builder_end(&props);
}
GVariant *menu_layout(int id, int depth) {
  GVariantBuilder children;
  g_variant_builder_init(&children, G_VARIANT_TYPE("av"));
  if (id == 0 && depth != 0)
    for (int child = 1; child <= 3; ++child)
      g_variant_builder_add(&children, "v", menu_layout(child, 0));
  return g_variant_new("(i@a{sv}@av)", id, menu_properties(id),
                       g_variant_builder_end(&children));
}
std::vector<guint8> icon_pixels() {
  // StatusNotifierItem pixels use network-order, straight-alpha ARGB.
  static_assert(sizeof(kRwPassTrayArgb) == 32 * 32 * 4,
                "The native tray icon must be a 32-pixel ARGB image");
  return {kRwPassTrayArgb, kRwPassTrayArgb + sizeof(kRwPassTrayArgb)};
}
GVariant *icon_pixmap(bool empty = false) {
  GVariantBuilder icons;
  g_variant_builder_init(&icons, G_VARIANT_TYPE("a(iiay)"));
  if (!empty) {
    auto pixels = icon_pixels();
    g_variant_builder_add(&icons, "(ii@ay)", 32, 32,
                          g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE,
                                                    pixels.data(),
                                                    pixels.size(), 1));
  }
  return g_variant_builder_end(&icons);
}
GVariant *property(GDBusConnection *, const gchar *, const gchar *,
                   const gchar *iface, const gchar *name, GError **,
                   gpointer data) {
  auto *self = static_cast<RwDesktop *>(data);
  if (strcmp(iface, kMenuInterface) == 0) {
    if (!strcmp(name, "Version"))
      return g_variant_new_uint32(3);
    if (!strcmp(name, "TextDirection"))
      return g_variant_new_string("ltr");
    if (!strcmp(name, "Status"))
      return g_variant_new_string("normal");
    if (!strcmp(name, "IconThemePath"))
      return g_variant_new_strv(nullptr, 0);
  } else {
    if (!strcmp(name, "Id"))
      return g_variant_new_string("rw-pass");
    if (!strcmp(name, "Title"))
      return g_variant_new_string("RW Pass");
    if (!strcmp(name, "Category"))
      return g_variant_new_string("ApplicationStatus");
    if (!strcmp(name, "Status"))
      return g_variant_new_string(self->enabled ? "Active" : "Passive");
    if (!strcmp(name, "WindowId"))
      return g_variant_new_int32(0);
    if (!strcmp(name, "Menu"))
      return g_variant_new_object_path(kMenu);
    if (!strcmp(name, "ItemIsMenu"))
      return g_variant_new_boolean(FALSE);
    if (!strcmp(name, "IconPixmap"))
      return icon_pixmap();
    if (!strcmp(name, "OverlayIconPixmap") ||
        !strcmp(name, "AttentionIconPixmap"))
      return icon_pixmap(true);
    if (!strcmp(name, "ToolTip"))
      return g_variant_new("(s@a(iiay)ss)", "", icon_pixmap(), "RW Pass",
                           "Encrypted password manager");
    return g_variant_new_string("");
  }
  return nullptr;
}
void popup(RwDesktop *self, guint button, guint32 time) {
  gtk_menu_popup(GTK_MENU(self->menu), nullptr, nullptr, nullptr, nullptr,
                 button, time);
}
void dbus_method(GDBusConnection *, const gchar *, const gchar *,
                 const gchar *iface, const gchar *method, GVariant *args,
                 GDBusMethodInvocation *call, gpointer data) {
  auto *self = static_cast<RwDesktop *>(data);
  if (self->disposed) {
    g_dbus_method_invocation_return_dbus_error(
        call, "org.freedesktop.DBus.Error.Failed", "Window closed");
    return;
  }
  if (!strcmp(iface, kItemInterface)) {
    if (!strcmp(method, "Activate") || !strcmp(method, "SecondaryActivate"))
      rw_desktop_show(self);
    else if (!strcmp(method, "ContextMenu"))
      popup(self, 3, gtk_get_current_event_time());
    else if (!strcmp(method, "ProvideXdgActivationToken")) {
      const char *token;
      g_variant_get(args, "(&s)", &token);
      gtk_window_set_startup_id(self->window, token);
    }
    g_dbus_method_invocation_return_value(call, nullptr);
    return;
  }
  if (!strcmp(method, "GetLayout")) {
    gint id, depth;
    g_variant_get_child(args, 0, "i", &id);
    g_variant_get_child(args, 1, "i", &depth);
    if (id < 0 || id > 3)
      id = 0;
    g_dbus_method_invocation_return_value(
        call, g_variant_new("(u@(ia{sv}av))", 1, menu_layout(id, depth)));
  } else if (!strcmp(method, "GetGroupProperties")) {
    GVariantBuilder values;
    g_variant_builder_init(&values, G_VARIANT_TYPE("a(ia{sv})"));
    g_autoptr(GVariant) ids = g_variant_get_child_value(args, 0);
    GVariantIter iter;
    gint id;
    g_variant_iter_init(&iter, ids);
    while (g_variant_iter_next(&iter, "i", &id))
      if (id >= 0 && id <= 3)
        g_variant_builder_add(&values, "(i@a{sv})", id, menu_properties(id));
    g_dbus_method_invocation_return_value(
        call, g_variant_new("(@a(ia{sv}))", g_variant_builder_end(&values)));
  } else if (!strcmp(method, "GetProperty")) {
    gint id;
    const char *name;
    g_variant_get(args, "(i&s)", &id, &name);
    g_autoptr(GVariant) props = menu_properties(id);
    g_autoptr(GVariant) value = g_variant_lookup_value(props, name, nullptr);
    if (value)
      g_dbus_method_invocation_return_value(call, g_variant_new("(v)", value));
    else
      g_dbus_method_invocation_return_dbus_error(
          call, "com.canonical.dbusmenu.Error.PropertyNotFound",
          "Unknown property");
  } else if (!strcmp(method, "Event")) {
    gint id;
    const char *event;
    g_variant_get_child(args, 0, "i", &id);
    g_variant_get_child(args, 1, "&s", &event);
    if (!strcmp(event, "clicked"))
      menu_action(self, id);
    g_dbus_method_invocation_return_value(call, nullptr);
  } else if (!strcmp(method, "EventGroup")) {
    g_autoptr(GVariant) events = g_variant_get_child_value(args, 0);
    GVariantIter iter;
    GVariant *item;
    g_variant_iter_init(&iter, events);
    while ((item = g_variant_iter_next_value(&iter))) {
      gint id;
      const char *event;
      g_variant_get_child(item, 0, "i", &id);
      g_variant_get_child(item, 1, "&s", &event);
      if (!strcmp(event, "clicked"))
        menu_action(self, id);
      g_variant_unref(item);
    }
    g_dbus_method_invocation_return_value(
        call, g_variant_new("(@ai)", g_variant_new_array(G_VARIANT_TYPE_INT32,
                                                         nullptr, 0)));
  } else if (!strcmp(method, "AboutToShow"))
    g_dbus_method_invocation_return_value(call, g_variant_new("(b)", FALSE));
  else if (!strcmp(method, "AboutToShowGroup"))
    g_dbus_method_invocation_return_value(
        call,
        g_variant_new("(@ai@ai)",
                      g_variant_new_array(G_VARIANT_TYPE_INT32, nullptr, 0),
                      g_variant_new_array(G_VARIANT_TYPE_INT32, nullptr, 0)));
}
const GDBusInterfaceVTable kVtable = {
    dbus_method, property, nullptr, {nullptr}};
struct WatcherCall {
  RwDesktop *self;
  guint epoch;
  guint query;
};
WatcherCall *watcher_call(RwDesktop *self, guint query = 0) {
  return new WatcherCall{retain(self), self->watcher_epoch, query};
}
void watcher_done(WatcherCall *call) {
  release(call->self);
  delete call;
}
void apply_host_state(WatcherCall *call, GVariant *reply) {
  auto *self = call->self;
  if (self->disposed || call->epoch != self->watcher_epoch ||
      call->query != self->host_query)
    return;
  self->host = false; // An invalid/latest failed query cannot authorize hiding.
  if (reply) {
    g_autoptr(GVariant) boxed = g_variant_get_child_value(reply, 0);
    g_autoptr(GVariant) value = g_variant_get_variant(boxed);
    if (g_variant_is_of_type(value, G_VARIANT_TYPE_BOOLEAN))
      self->host = g_variant_get_boolean(value);
  }
  update_tray(self);
}
void host_state(GObject *object, GAsyncResult *result, gpointer data) {
  auto *call = static_cast<WatcherCall *>(data);
  g_autoptr(GVariant) reply =
      g_dbus_connection_call_finish(G_DBUS_CONNECTION(object), result, nullptr);
  apply_host_state(call, reply);
  watcher_done(call);
}
void query_host(RwDesktop *self) {
  if (self->bus)
    g_dbus_connection_call(
        self->bus, kWatcher, "/StatusNotifierWatcher",
        "org.freedesktop.DBus.Properties", "Get",
        g_variant_new("(ss)", kWatcher, "IsStatusNotifierHostRegistered"),
        G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 2000, self->cancel,
        host_state, watcher_call(self, ++self->host_query));
}
void registered(GObject *object, GAsyncResult *result, gpointer data) {
  auto *call = static_cast<WatcherCall *>(data);
  auto *self = call->self;
  g_autoptr(GVariant) reply =
      g_dbus_connection_call_finish(G_DBUS_CONNECTION(object), result, nullptr);
  if (!self->disposed && call->epoch == self->watcher_epoch) {
    self->registered = reply != nullptr;
    query_host(self);
    update_tray(self);
  }
  watcher_done(call);
}
void watcher_signal(GDBusConnection *, const gchar *, const gchar *,
                    const gchar *, const gchar *, GVariant *, gpointer data) {
  query_host(static_cast<RwDesktop *>(data));
}
void watcher_appeared(GDBusConnection *bus, const gchar *, const gchar *,
                      gpointer data) {
  auto *self = static_cast<RwDesktop *>(data);
  if (self->disposed)
    return;
  ++self->watcher_epoch;
  if (!self->bus) {
    self->bus = G_DBUS_CONNECTION(g_object_ref(bus));
    g_autoptr(GDBusNodeInfo) info = g_dbus_node_info_new_for_xml(kXml, nullptr);
    self->item_registration = g_dbus_connection_register_object(
        bus, kItem, info->interfaces[0], &kVtable, self, nullptr, nullptr);
    self->menu_registration = g_dbus_connection_register_object(
        bus, kMenu, info->interfaces[1], &kVtable, self, nullptr, nullptr);
    self->signal = g_dbus_connection_signal_subscribe(
        bus, kWatcher, kWatcher, nullptr, "/StatusNotifierWatcher", nullptr,
        G_DBUS_SIGNAL_FLAGS_NONE, watcher_signal, self, nullptr);
  }
  if (self->item_registration && self->menu_registration)
    g_dbus_connection_call(bus, kWatcher, "/StatusNotifierWatcher", kWatcher,
                           "RegisterStatusNotifierItem",
                           g_variant_new("(s)", kItem), nullptr,
                           G_DBUS_CALL_FLAGS_NONE, 2000, self->cancel,
                           registered, watcher_call(self));
}
void watcher_vanished(GDBusConnection *, const gchar *, gpointer data) {
  auto *self = static_cast<RwDesktop *>(data);
  ++self->watcher_epoch;
  self->registered = false;
  self->host = false;
  update_tray(self);
}
gboolean close_window(GtkWidget *, GdkEvent *, gpointer data) {
  auto *self = static_cast<RwDesktop *>(data);
  if (self->enabled) {
    if (tray_available(self))
      gtk_widget_hide(GTK_WIDGET(self->window));
    else
      gtk_window_iconify(self->window);
  } else
    request_event(self, "quit");
  return TRUE;
}
void method_call(FlMethodChannel *, FlMethodCall *call, gpointer data) {
  auto *self = static_cast<RwDesktop *>(data);
  const char *method = fl_method_call_get_name(call);
  if (!strcmp(method, "configure")) {
    FlValue *args = fl_method_call_get_args(call);
    FlValue *enabled = args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP
                           ? fl_value_lookup_string(args, "closeToTray")
                           : nullptr;
    self->enabled = !enabled ||
                    fl_value_get_type(enabled) != FL_VALUE_TYPE_BOOL ||
                    fl_value_get_bool(enabled);
    update_tray(self);
    if (!self->enabled)
      rw_desktop_show(self);
    if (self->bus)
      g_dbus_connection_emit_signal(
          self->bus, nullptr, kItem, kItemInterface, "NewStatus",
          g_variant_new("(s)", self->enabled ? "Active" : "Passive"), nullptr);
  } else if (!strcmp(method, "show"))
    rw_desktop_show(self);
  else if (!strcmp(method, "quit")) {
    GApplication *application =
        G_APPLICATION(gtk_window_get_application(self->window));
    if (application)
      g_idle_add_full(
          G_PRIORITY_DEFAULT_IDLE,
          [](gpointer app) -> gboolean {
            // Dispose Flutter views and their renderers while GTK's main loop
            // is still alive, after the graceful Dart quit has completed.
            while (GList *windows =
                       gtk_application_get_windows(GTK_APPLICATION(app)))
              gtk_widget_destroy(GTK_WIDGET(windows->data));
            g_application_quit(G_APPLICATION(app));
            return G_SOURCE_REMOVE;
          },
          g_object_ref(application), g_object_unref);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  g_autoptr(FlValue) result = fl_value_new_bool(TRUE);
  fl_method_call_respond_success(call, result, nullptr);
}
} // namespace
void rw_desktop_show(RwDesktop *self) {
  if (!self || self->disposed || !self->window)
    return;
  gtk_widget_show(GTK_WIDGET(self->window));
  gtk_window_deiconify(self->window);
  gtk_window_present(self->window);
}
RwDesktop *rw_desktop_register(GtkWindow *window,
                               FlBinaryMessenger *messenger) {
  auto *self = new RwDesktop();
  self->window = window;
  g_object_add_weak_pointer(G_OBJECT(window),
                            reinterpret_cast<gpointer *>(&self->window));
  if (messenger) {
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    self->channel = fl_method_channel_new(messenger, "rw_pass/desktop",
                                          FL_METHOD_CODEC(codec));
    fl_method_channel_set_method_call_handler(self->channel, method_call, self,
                                              nullptr);
  }
  self->menu = gtk_menu_new();
  g_object_ref_sink(self->menu);
  for (int id = 1; id <= 3; ++id) {
    GtkWidget *item = gtk_menu_item_new_with_label(label(id));
    g_object_set_data(G_OBJECT(item), "rw-action", GINT_TO_POINTER(id));
    g_signal_connect(
        item, "activate", G_CALLBACK(+[](GtkMenuItem *item, gpointer data) {
          menu_action(
              static_cast<RwDesktop *>(data),
              GPOINTER_TO_INT(g_object_get_data(G_OBJECT(item), "rw-action")));
        }),
        self);
    gtk_menu_shell_append(GTK_MENU_SHELL(self->menu), item);
  }
  gtk_widget_show_all(self->menu);
  auto argb = icon_pixels();
  std::vector<guint8> rgba(argb.size());
  for (int i = 0; i < 32 * 32; ++i) {
    rgba[i * 4] = argb[i * 4 + 1];
    rgba[i * 4 + 1] = argb[i * 4 + 2];
    rgba[i * 4 + 2] = argb[i * 4 + 3];
    rgba[i * 4 + 3] = argb[i * 4];
  }
  g_autoptr(GBytes) bytes = g_bytes_new(rgba.data(), rgba.size());
  g_autoptr(GdkPixbuf) pixbuf = gdk_pixbuf_new_from_bytes(
      bytes, GDK_COLORSPACE_RGB, TRUE, 8, 32, 32, 128);
  self->fallback = gtk_status_icon_new_from_pixbuf(pixbuf);
  gtk_status_icon_set_title(self->fallback, "RW Pass");
  gtk_status_icon_set_tooltip_text(self->fallback, "RW Pass");
  g_signal_connect(self->fallback, "activate",
                   G_CALLBACK(+[](GtkStatusIcon *, gpointer data) {
                     rw_desktop_show(static_cast<RwDesktop *>(data));
                   }),
                   self);
  g_signal_connect(
      self->fallback, "popup-menu",
      G_CALLBACK(+[](GtkStatusIcon *, guint button, guint time, gpointer data) {
        popup(static_cast<RwDesktop *>(data), button, time);
      }),
      self);
  g_signal_connect(self->fallback, "notify::embedded",
                   G_CALLBACK(+[](GObject *, GParamSpec *, gpointer data) {
                     update_tray(static_cast<RwDesktop *>(data));
                   }),
                   self);
  g_signal_connect(window, "delete-event", G_CALLBACK(close_window), self);
  self->watch = g_bus_watch_name(
      G_BUS_TYPE_SESSION, kWatcher, G_BUS_NAME_WATCHER_FLAGS_NONE,
      watcher_appeared, watcher_vanished, self, nullptr);
  return self;
}
void rw_desktop_free(RwDesktop *self) {
  if (!self || self->disposed)
    return;
  self->disposed = true;
  g_cancellable_cancel(self->cancel);
  if (self->watch)
    g_bus_unwatch_name(self->watch);
  if (self->window) {
    g_signal_handlers_disconnect_by_data(self->window, self);
    g_object_remove_weak_pointer(G_OBJECT(self->window),
                                 reinterpret_cast<gpointer *>(&self->window));
    self->window = nullptr;
  }
  if (self->channel) {
    fl_method_channel_set_method_call_handler(self->channel, nullptr, nullptr,
                                              nullptr);
    g_object_unref(self->channel);
    self->channel = nullptr;
  }
  if (self->fallback) {
    g_signal_handlers_disconnect_by_data(self->fallback, self);
    gtk_status_icon_set_visible(self->fallback, FALSE);
    g_clear_object(&self->fallback);
  }
  if (self->menu) {
    gtk_widget_destroy(self->menu);
    g_clear_object(&self->menu);
  }
  if (self->bus) {
    if (self->signal)
      g_dbus_connection_signal_unsubscribe(self->bus, self->signal);
    if (self->item_registration)
      g_dbus_connection_unregister_object(self->bus, self->item_registration);
    if (self->menu_registration)
      g_dbus_connection_unregister_object(self->bus, self->menu_registration);
    g_clear_object(&self->bus);
  }
  release(self);
}
G_GNUC_END_IGNORE_DEPRECATIONS
