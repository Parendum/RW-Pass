// Runs only under an isolated X display and private session bus. No vault/core.
#include "../desktop_bridge.cc"
#include <functional>
#include <string>

struct TestMessenger {
  GObject parent;
  FlBinaryMessengerMessageHandler handler;
  gpointer handler_data;
  GDestroyNotify handler_destroy;
  GBytes *response;
  std::vector<std::string> *events;
};
struct TestMessengerClass {
  GObjectClass parent;
};
static void messenger_interface(FlBinaryMessengerInterface *iface);
G_DEFINE_TYPE_WITH_CODE(TestMessenger, test_messenger, G_TYPE_OBJECT,
                        G_IMPLEMENT_INTERFACE(fl_binary_messenger_get_type(),
                                              messenger_interface))
static void test_messenger_finalize(GObject *object) {
  auto *self = reinterpret_cast<TestMessenger *>(object);
  if (self->handler_destroy)
    self->handler_destroy(self->handler_data);
  g_clear_pointer(&self->response, g_bytes_unref);
  delete self->events;
  G_OBJECT_CLASS(test_messenger_parent_class)->finalize(object);
}
static void test_messenger_class_init(TestMessengerClass *klass) {
  G_OBJECT_CLASS(klass)->finalize = test_messenger_finalize;
}
static void test_messenger_init(TestMessenger *self) {
  self->events = new std::vector<std::string>();
}
static void messenger_interface(FlBinaryMessengerInterface *iface) {
  iface->set_message_handler_on_channel =
      [](FlBinaryMessenger *object, const gchar *channel,
         FlBinaryMessengerMessageHandler handler, gpointer data,
         GDestroyNotify destroy) {
        auto *self = reinterpret_cast<TestMessenger *>(object);
        g_assert_cmpstr(channel, ==, "rw_pass/desktop");
        if (self->handler_destroy)
          self->handler_destroy(self->handler_data);
        self->handler = handler;
        self->handler_data = data;
        self->handler_destroy = destroy;
      };
  iface->send_response = [](FlBinaryMessenger *object,
                            FlBinaryMessengerResponseHandle *, GBytes *response,
                            GError **) -> gboolean {
    auto *self = reinterpret_cast<TestMessenger *>(object);
    g_clear_pointer(&self->response, g_bytes_unref);
    self->response = g_bytes_ref(response);
    return TRUE;
  };
  iface->send_on_channel = [](FlBinaryMessenger *object, const gchar *channel,
                              GBytes *bytes, GCancellable *cancel,
                              GAsyncReadyCallback callback, gpointer data) {
    auto *self = reinterpret_cast<TestMessenger *>(object);
    g_assert_cmpstr(channel, ==, "rw_pass/desktop");
    g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
    g_autofree gchar *name = nullptr;
    g_autoptr(FlValue) args = nullptr;
    auto *methods = FL_METHOD_CODEC_GET_CLASS(codec);
    g_assert_true(methods->decode_method_call(FL_METHOD_CODEC(codec), bytes,
                                              &name, &args, nullptr));
    self->events->emplace_back(name);
    if (callback) {
      GTask *task = g_task_new(object, cancel, callback, data);
      g_autoptr(FlValue) value = fl_value_new_bool(TRUE);
      g_task_return_pointer(task,
                            methods->encode_success_envelope(
                                FL_METHOD_CODEC(codec), value, nullptr),
                            reinterpret_cast<GDestroyNotify>(g_bytes_unref));
      g_object_unref(task);
    }
  };
  iface->send_on_channel_finish = [](FlBinaryMessenger *, GAsyncResult *result,
                                     GError **error) -> GBytes * {
    return static_cast<GBytes *>(
        g_task_propagate_pointer(G_TASK(result), error));
  };
  iface->resize_channel = [](FlBinaryMessenger *, const gchar *, int64_t) {};
  iface->set_warns_on_channel_overflow = [](FlBinaryMessenger *, const gchar *,
                                            bool) {};
  iface->shutdown = [](FlBinaryMessenger *) {};
}
struct TestHandle {
  FlBinaryMessengerResponseHandle parent;
};
struct TestHandleClass {
  FlBinaryMessengerResponseHandleClass parent;
};
G_DEFINE_TYPE(TestHandle, test_handle,
              fl_binary_messenger_response_handle_get_type())
static void test_handle_init(TestHandle *) {}
static void test_handle_class_init(TestHandleClass *) {}
static void invoke(TestMessenger *self, const char *method,
                   FlValue *args = nullptr) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  auto *methods = FL_METHOD_CODEC_GET_CLASS(codec);
  g_autoptr(GBytes) bytes = methods->encode_method_call(FL_METHOD_CODEC(codec),
                                                        method, args, nullptr);
  auto *handle =
      static_cast<TestHandle *>(g_object_new(test_handle_get_type(), nullptr));
  self->handler(FL_BINARY_MESSENGER(self), "rw_pass/desktop", bytes,
                FL_BINARY_MESSENGER_RESPONSE_HANDLE(handle),
                self->handler_data);
  g_object_unref(handle);
  g_assert_nonnull(self->response);
  g_autoptr(FlMethodResponse) response =
      methods->decode_response(FL_METHOD_CODEC(codec), self->response, nullptr);
  g_assert_true(FL_IS_METHOD_SUCCESS_RESPONSE(response));
  g_assert_true(fl_value_get_bool(fl_method_success_response_get_result(
      FL_METHOD_SUCCESS_RESPONSE(response))));
}
static void pump_until(std::function<bool()> condition) {
  const gint64 deadline = g_get_monotonic_time() + 3000000;
  while (!condition() && g_get_monotonic_time() < deadline) {
    for (int i = 0; i < 100 && g_main_context_iteration(nullptr, FALSE); ++i) {
    }
    g_usleep(1000);
  }
  g_assert_true(condition());
}
static void pump() {
  const auto deadline = g_get_monotonic_time() + 50000;
  while (g_get_monotonic_time() < deadline) {
    for (int i = 0; i < 100 && g_main_context_iteration(nullptr, FALSE); ++i) {
    }
    g_usleep(1000);
  }
}
static GtkApplication *test_app = nullptr;
struct Fixture {
  GtkApplication *app = nullptr;
  GtkWindow *window;
  TestMessenger *messenger = static_cast<TestMessenger *>(
      g_object_new(test_messenger_get_type(), nullptr));
  RwDesktop *desktop;
  Fixture() {
    app = GTK_APPLICATION(g_object_ref(test_app));
    window = GTK_WINDOW(gtk_application_window_new(app));
    g_object_ref_sink(window);
    gtk_window_set_title(window, "Disposable RW Pass native tray test");
    gtk_window_set_default_size(window, 400, 250);
    gtk_widget_show(GTK_WIDGET(window));
    desktop = rw_desktop_register(window, FL_BINARY_MESSENGER(messenger));
    pump();
  }
  ~Fixture() {
    rw_desktop_free(desktop);
    pump();
    gtk_widget_destroy(GTK_WIDGET(window));
    g_object_unref(window);
    g_object_unref(messenger);
    g_object_unref(app);
    pump();
  }
  void close() {
    gboolean handled = FALSE;
    g_signal_emit_by_name(window, "delete-event", nullptr, &handled);
    g_assert_true(handled);
    pump();
  }
  void configure(bool enabled) {
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "closeToTray", fl_value_new_bool(enabled));
    invoke(messenger, "configure", args);
    pump();
  }
};
static bool watcher_host = true;
static bool watcher_query_fails = false;
static void watcher_method(GDBusConnection *, const gchar *, const gchar *,
                           const gchar *, const gchar *name, GVariant *args,
                           GDBusMethodInvocation *call, gpointer) {
  g_assert_cmpstr(name, ==, "RegisterStatusNotifierItem");
  const char *path;
  g_variant_get(args, "(&s)", &path);
  g_assert_cmpstr(path, ==, kItem);
  g_dbus_method_invocation_return_value(call, nullptr);
}
static GVariant *watcher_property(GDBusConnection *, const gchar *,
                                  const gchar *, const gchar *,
                                  const gchar *name, GError **error, gpointer) {
  if (watcher_query_fails) {
    g_set_error_literal(error, G_IO_ERROR, G_IO_ERROR_FAILED,
                        "Disposable host failure");
    return nullptr;
  }
  if (!strcmp(name, "IsStatusNotifierHostRegistered"))
    return g_variant_new_boolean(watcher_host);
  return nullptr;
}
struct Watcher {
  GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, nullptr);
  guint object;
  Watcher() {
    watcher_host = true;
    watcher_query_fails = false;
    g_autoptr(GDBusNodeInfo) info = g_dbus_node_info_new_for_xml(
        "<node><interface name='org.kde.StatusNotifierWatcher'><method "
        "name='RegisterStatusNotifierItem'><arg type='s' "
        "direction='in'/></method><property "
        "name='IsStatusNotifierHostRegistered' type='b' access='read'/><signal "
        "name='StatusNotifierHostRegistered'/><signal "
        "name='StatusNotifierHostUnregistered'/></interface></node>",
        nullptr);
    static const GDBusInterfaceVTable table = {
        watcher_method, watcher_property, nullptr, {nullptr}};
    object = g_dbus_connection_register_object(bus, "/StatusNotifierWatcher",
                                               info->interfaces[0], &table,
                                               nullptr, nullptr, nullptr);
    g_assert_cmpuint(object, >, 0);
    g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
        bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "RequestName",
        g_variant_new("(su)", kWatcher, 0), nullptr, G_DBUS_CALL_FLAGS_NONE,
        1000, nullptr, nullptr);
    g_assert_nonnull(reply);
  }
  void host(bool available) {
    watcher_host = available;
    g_dbus_connection_emit_signal(bus, nullptr, "/StatusNotifierWatcher",
                                  kWatcher,
                                  available ? "StatusNotifierHostRegistered"
                                            : "StatusNotifierHostUnregistered",
                                  nullptr, nullptr);
  }
  ~Watcher() {
    g_dbus_connection_unregister_object(bus, object);
    g_autoptr(GVariant) reply = g_dbus_connection_call_sync(
        bus, "org.freedesktop.DBus", "/org/freedesktop/DBus",
        "org.freedesktop.DBus", "ReleaseName", g_variant_new("(s)", kWatcher),
        nullptr, G_DBUS_CALL_FLAGS_NONE, 1000, nullptr, nullptr);
    g_object_unref(bus);
    pump();
  }
};
static GVariant *remote(RwDesktop *desktop, const char *iface, const char *path,
                        const char *method, GVariant *args) {
  struct Reply {
    bool done = false;
    GVariant *value = nullptr;
    GError *error = nullptr;
  } reply;
  g_dbus_connection_call(
      desktop->bus, g_dbus_connection_get_unique_name(desktop->bus), path,
      iface, method, args, nullptr, G_DBUS_CALL_FLAGS_NONE, 1000, nullptr,
      [](GObject *object, GAsyncResult *result, gpointer data) {
        auto *reply = static_cast<Reply *>(data);
        reply->value = g_dbus_connection_call_finish(G_DBUS_CONNECTION(object),
                                                     result, &reply->error);
        reply->done = true;
      },
      &reply);
  pump_until([&] { return reply.done; });
  g_assert_no_error(reply.error);
  return reply.value;
}
static void no_host() {
  Fixture f;
  g_assert_false(tray_available(f.desktop));
  f.close();
  // Window-manager minimization retains a mapped/visible GTK window, never
  // hide.
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f.window)));
  pump_until([&] {
    return (gdk_window_get_state(gtk_widget_get_window(GTK_WIDGET(f.window))) &
            GDK_WINDOW_STATE_ICONIFIED) != 0;
  });
  invoke(f.messenger, "show");
  pump_until([&] {
    return (gdk_window_get_state(gtk_widget_get_window(GTK_WIDGET(f.window))) &
            GDK_WINDOW_STATE_ICONIFIED) == 0 &&
           gtk_widget_get_mapped(GTK_WIDGET(f.window));
  });
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f.window)));
}
static void close_show_and_loss() {
  Watcher watcher;
  Fixture f;
  pump_until([&] { return tray_available(f.desktop); });
  f.close();
  g_assert_false(gtk_widget_get_visible(GTK_WIDGET(f.window)));
  g_assert_cmpuint(g_list_length(gtk_application_get_windows(f.app)), ==, 1);
  invoke(f.messenger, "show");
  pump();
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f.window)));
  f.close();
  watcher.host(false);
  pump_until([&] {
    return !tray_available(f.desktop) &&
           gtk_widget_get_visible(GTK_WIDGET(f.window));
  });
  watcher.host(true);
  pump_until([&] { return tray_available(f.desktop); });
  f.close();
  f.configure(false);
  g_assert_true(gtk_widget_get_visible(GTK_WIDGET(f.window)));
  f.close();
  pump_until([&] { return !f.messenger->events->empty(); });
  g_assert_cmpstr(f.messenger->events->back().c_str(), ==, "quit");
}
static void query_failure_and_stale_result() {
  Watcher watcher;
  Fixture f;
  pump_until([&] { return tray_available(f.desktop); });
  f.close();
  g_assert_false(gtk_widget_get_visible(GTK_WIDGET(f.window)));
  watcher_query_fails = true;
  watcher.host(true);
  pump_until([&] {
    return !tray_available(f.desktop) &&
           gtk_widget_get_visible(GTK_WIDGET(f.window));
  });
  g_autoptr(GVariant) yes =
      g_variant_ref_sink(g_variant_new("(v)", g_variant_new_boolean(TRUE)));
  WatcherCall old{f.desktop, f.desktop->watcher_epoch,
                  f.desktop->host_query - 1};
  apply_host_state(&old, yes);
  g_assert_false(tray_available(f.desktop));
  watcher_query_fails = false;
  watcher.host(true);
  pump_until([&] { return tray_available(f.desktop); });
}
static void tray_menu() {
  Watcher watcher;
  Fixture f;
  pump_until([&] { return tray_available(f.desktop); });
  g_autoptr(GVariant) layout =
      remote(f.desktop, kMenuInterface, kMenu, "GetLayout",
             g_variant_new("(iias)", 0, -1, nullptr));
  g_autofree gchar *text = g_variant_print(layout, FALSE);
  g_assert_nonnull(strstr(text, "Show RW Pass"));
  g_assert_nonnull(strstr(text, "Lock"));
  g_assert_nonnull(strstr(text, "Quit"));
  f.close();
  g_autoptr(GVariant) lock =
      remote(f.desktop, kMenuInterface, kMenu, "Event",
             g_variant_new("(isvu)", 2, "clicked", g_variant_new_int32(0), 0));
  pump_until([&] { return !f.messenger->events->empty(); });
  g_assert_cmpstr(f.messenger->events->back().c_str(), ==, "lock");
  g_assert_false(
      gtk_widget_get_visible(GTK_WIDGET(f.window))); // no unlocked-vault flash
  g_autoptr(GVariant) quit =
      remote(f.desktop, kMenuInterface, kMenu, "Event",
             g_variant_new("(isvu)", 3, "clicked", g_variant_new_int32(0), 0));
  pump_until([&] { return f.messenger->events->back() == "quit"; });
  g_assert_true(gtk_widget_get_visible(
      GTK_WIDGET(f.window))); // graceful dialog can appear
  g_assert_cmpuint(g_list_length(gtk_application_get_windows(f.app)), ==,
                   1); // request does not exit
}
static void quit_method() {
  Fixture f;
  g_signal_connect(f.app, "activate",
                   G_CALLBACK(+[](GApplication *, gpointer) {}), nullptr);
  g_idle_add(
      [](gpointer data) -> gboolean {
        auto *f = static_cast<Fixture *>(data);
        invoke(f->messenger, "quit");
        return G_SOURCE_REMOVE;
      },
      &f);
  const gint64 start = g_get_monotonic_time();
  g_assert_cmpint(g_application_run(G_APPLICATION(f.app), 0, nullptr), ==, 0);
  g_assert_cmpint(g_get_monotonic_time() - start, <, 1000000);
  g_assert_null(gtk_application_get_windows(f.app));
}
int main(int argc, char **argv) {
  g_test_init(&argc, &argv, nullptr);
  gtk_init(&argc, &argv);
  test_app = gtk_application_new("wang.ruiz.rw_pass.tray.test",
                                 G_APPLICATION_NON_UNIQUE);
  g_assert_true(
      g_application_register(G_APPLICATION(test_app), nullptr, nullptr));
  g_test_add_func("/desktop/no-host-minimize-fallback", no_host);
  g_test_add_func("/desktop/tray-close-show-host-loss-disable",
                  close_show_and_loss);
  g_test_add_func("/desktop/dbus-menu-lock-quit-requests", tray_menu);
  g_test_add_func("/desktop/failed-latest-query-ignores-stale-true",
                  query_failure_and_stale_result);
  g_test_add_func("/desktop/explicit-quit-exits-loop", quit_method);
  const int result = g_test_run();
  g_object_unref(test_app);
  return result;
}
