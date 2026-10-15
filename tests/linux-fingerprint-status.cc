// Exercise the production signal handler without a reader or stored secrets.
#include "../app/linux/runner/platform_bridge.cc"
#include <atomic>

static void signal(Verify* verify, const char* status, bool done) {
  g_autoptr(GVariant) params = g_variant_ref_sink(g_variant_new("(sb)", status, done));
  verify_signal(nullptr, nullptr, nullptr, nullptr, nullptr, params, verify);
}

static void only_terminal_match_authorizes() {
  Verify verify{g_main_loop_new(nullptr, FALSE), false, UnlockError::Timeout, false};
  signal(&verify, "verify-retry-scan", false);
  g_assert_false(verify.matched);
  signal(&verify, "verify-match", false);
  g_assert_false(verify.matched);
  signal(&verify, "verify-match", true);
  g_assert_true(verify.matched);
  g_main_loop_unref(verify.loop);
}

static void rejection_and_device_failure_stay_distinct() {
  Verify verify{g_main_loop_new(nullptr, FALSE), false, UnlockError::Timeout, false};
  signal(&verify, "verify-no-match", true);
  g_assert_false(verify.matched);
  g_assert_cmpstr(unlock_error_code(verify.error), ==, "fingerprint_no_match");
  signal(&verify, "verify-disconnected", true);
  g_assert_false(verify.matched);
  g_assert_true(verify.disconnected);
  g_assert_cmpstr(unlock_error_code(verify.error), ==, "fingerprint_unavailable");
  signal(&verify, "unknown-future-status", true);
  g_assert_false(verify.matched);
  g_assert_cmpstr(unlock_error_code(verify.error), ==, "fingerprint_failed");
  g_main_loop_unref(verify.loop);
}

static void secret_value_text_and_empty_round_trip() {
  for(const char* secret : {"disposable-native-storage-test", "", "disposable-\xc3\xb1-\xe5\xaf\x86\xe7\xa0\x81"}) {
    g_autoptr(SecretValue) value=secret_value_new(secret,-1,"text/plain");
    const gchar* text=secret_value_get_text(value);
    g_assert_nonnull(text);
    g_assert_cmpstr(text,==,secret);
  }
}
static void cancellation_selects_only_authentication_tasks() {
  g_autoptr(GCancellable) auth_cancel=g_cancellable_new();
  g_autoptr(GCancellable) metadata_cancel=g_cancellable_new();
  g_autoptr(GTask) auth=g_task_new(nullptr,auth_cancel,nullptr,nullptr);
  g_autoptr(GTask) metadata=g_task_new(nullptr,metadata_cancel,nullptr,nullptr);
  g_task_set_task_data(auth,new Operation{nullptr,true},[](gpointer p){delete static_cast<Operation*>(p);});
  g_task_set_task_data(metadata,new Operation{nullptr,false},[](gpointer p){delete static_cast<Operation*>(p);});
  active_tasks.push_back(G_TASK(g_object_ref(auth)));
  active_tasks.push_back(G_TASK(g_object_ref(metadata)));
  cancel_biometric_operations();
  g_assert_true(g_cancellable_is_cancelled(auth_cancel));
  g_assert_false(g_cancellable_is_cancelled(metadata_cancel));
  cancel_biometric_operations(); // Repeated lock/cancel is idempotent.
  for(auto* task:active_tasks)g_object_unref(task);
  active_tasks.clear();
  g_task_return_boolean(auth,FALSE);
  g_task_return_boolean(metadata,FALSE);
}
struct StalledServiceTest {
  GMainLoop* loop;
  std::atomic<bool> requested{false};
  std::atomic<bool> worker_done{false};
  bool cancelled=false;
  bool timed_out=false;
};
static void secret_service_stall_is_bounded_and_worker_finishes() {
  StalledServiceTest state{g_main_loop_new(nullptr,FALSE)};
  g_autofree gchar* address=g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION,nullptr,nullptr);
  g_autoptr(GDBusConnection) server=g_dbus_connection_new_for_address_sync(address,
      static_cast<GDBusConnectionFlags>(G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION),nullptr,nullptr,nullptr);
  g_assert_nonnull(server);
  g_dbus_connection_set_exit_on_close(server,FALSE);
  g_autoptr(GVariant) owned=g_dbus_connection_call_sync(server,"org.freedesktop.DBus","/org/freedesktop/DBus",
      "org.freedesktop.DBus","RequestName",g_variant_new("(su)","org.freedesktop.secrets",0),G_VARIANT_TYPE("(u)"),G_DBUS_CALL_FLAGS_NONE,1000,nullptr,nullptr);
  g_assert_nonnull(owned);
  guint filter=g_dbus_connection_add_filter(server,[](GDBusConnection*,GDBusMessage* message,gboolean incoming,gpointer p)->GDBusMessage* {
    if(incoming && g_dbus_message_get_message_type(message)==G_DBUS_MESSAGE_TYPE_METHOD_CALL &&
       g_strcmp0(g_dbus_message_get_interface(message),"org.freedesktop.DBus.Properties")==0 &&
       g_strcmp0(g_dbus_message_get_member(message),"GetAll")==0) {
      static_cast<StalledServiceTest*>(p)->requested=true;
      g_object_unref(message);return nullptr; // Intentionally never reply.
    }
    return message;
  },&state,nullptr);
  g_autoptr(GCancellable) cancellable=g_cancellable_new();
  g_autoptr(GTask) task=g_task_new(nullptr,cancellable,[](GObject*,GAsyncResult* result,gpointer p) {
    auto* state=static_cast<StalledServiceTest*>(p);
    auto* operation=static_cast<Operation*>(g_task_get_task_data(G_TASK(result)));
    if(operation->deadline){g_source_destroy(operation->deadline);g_source_unref(operation->deadline);operation->deadline=nullptr;}
    state->timed_out=operation->timed_out;
    g_autoptr(GError) error=nullptr;
    g_task_propagate_pointer(G_TASK(result),&error);
    state->cancelled=g_error_matches(error,G_IO_ERROR,G_IO_ERROR_CANCELLED);
    g_main_loop_quit(state->loop);
  },&state);
  g_task_set_task_data(task,new Operation{nullptr,true},[](gpointer p){delete static_cast<Operation*>(p);});
  g_object_set_data(G_OBJECT(task),"test-state",&state);
  g_task_set_return_on_cancel(task,TRUE);
  attach_deadline(task,150);
  const gint64 start=g_get_monotonic_time();
  g_task_run_in_thread(task,[](GTask* task,gpointer,gpointer,GCancellable* cancellable) {
    auto* state=static_cast<StalledServiceTest*>(g_object_get_data(G_OBJECT(task),"test-state"));
    g_autoptr(GError) error=nullptr;
    g_autoptr(SecretService) service=open_secret_service(cancellable,&error);
    state->worker_done=true;
    if(error)g_task_return_error(task,g_steal_pointer(&error));
    else g_task_return_pointer(task,nullptr,nullptr);
  });
  g_main_loop_run(state.loop);
  g_assert_true(state.cancelled);
  g_assert_true(state.timed_out);
  g_assert_true(state.requested);
  g_assert_cmpint(g_get_monotonic_time()-start,<,G_TIME_SPAN_SECOND);
  const gint64 end=g_get_monotonic_time()+G_TIME_SPAN_SECOND;
  while(!state.worker_done && g_get_monotonic_time()<end){g_main_context_iteration(nullptr,FALSE);g_usleep(1000);}
  g_assert_true(state.worker_done); // No worker remains hung in libsecret.
  g_dbus_connection_remove_filter(server,filter);
  g_dbus_connection_close_sync(server,nullptr,nullptr);
  g_main_loop_unref(state.loop);
}
static void cancelled_verification_context_exits_promptly() {
  g_autoptr(GCancellable) cancellable=g_cancellable_new();
  g_autoptr(GMainContext) context=g_main_context_new();
  Verify verify{g_main_loop_new(context,FALSE),false,UnlockError::Timeout,false};
  GSource* source=g_cancellable_source_new(cancellable);
  g_source_set_callback(source,G_SOURCE_FUNC(+[](GCancellable*,gpointer p)->gboolean {
    g_main_loop_quit(static_cast<Verify*>(p)->loop);return G_SOURCE_REMOVE;
  }),&verify,nullptr);
  g_source_attach(source,context);
  g_cancellable_cancel(cancellable); // Cancellation before loop entry must work.
  const gint64 start=g_get_monotonic_time();
  g_main_loop_run(verify.loop);
  g_assert_false(verify.matched);
  g_assert_cmpint(g_get_monotonic_time()-start,<,G_TIME_SPAN_SECOND);
  g_source_destroy(source);g_source_unref(source);g_main_loop_unref(verify.loop);
}

static std::string prepared_ticket(const char* vault,GCancellable* owner,gint64 now=100) {
  g_autoptr(GError) error=nullptr;
  const std::string ticket=issue_preparation(vault,current_preparation_generation(),owner,&error,now);
  g_assert_no_error(error);g_assert_cmpuint(ticket.size(),==,64);
  return ticket;
}
static void preparation_is_scoped_and_single_use() {
  revoke_preparations();g_autoptr(GCancellable) owner=g_cancellable_new();
  const auto first=prepared_ticket("disposable-vault-a",owner);
  const auto second=prepared_ticket("disposable-vault-a",owner);
  g_assert_true(first!=second);
  g_assert_true(consume_preparation(first.c_str(),"disposable-vault-a",101));
  g_assert_false(consume_preparation(first.c_str(),"disposable-vault-a",101));
  g_assert_false(consume_preparation(second.c_str(),"disposable-vault-b",101));
  g_assert_false(consume_preparation(second.c_str(),"disposable-vault-a",101));
  g_assert_false(consume_preparation("invalid-public-test-token","disposable-vault-a",101));
  g_assert_false(consume_preparation(nullptr,"disposable-vault-a",101));
  g_assert_cmpstr(unlock_error_code(UnlockError::AuthorizationExpired),==,"authorization_expired");
}
static void preparation_expires_at_120_seconds() {
  revoke_preparations();g_autoptr(GCancellable) owner=g_cancellable_new();
  const auto before=prepared_ticket("disposable-vault",owner);
  const auto at=prepared_ticket("disposable-vault",owner);
  g_assert_true(consume_preparation(before.c_str(),"disposable-vault",100+preparation_lifetime-1));
  g_assert_false(consume_preparation(at.c_str(),"disposable-vault",100+preparation_lifetime));
}
static void cancellation_revokes_completed_and_late_preparations() {
  revoke_preparations();g_autoptr(GCancellable) owner=g_cancellable_new();
  const auto first=prepared_ticket("disposable-vault",owner);
  const auto generation=current_preparation_generation();
  cancel_biometric_operations();
  g_assert_false(consume_preparation(first.c_str(),"disposable-vault",101));
  g_autoptr(GError) error=nullptr;
  const auto late=issue_preparation("disposable-vault",generation,owner,&error,101);
  g_assert_true(late.empty());g_assert_error(error,G_IO_ERROR,G_IO_ERROR_CANCELLED);
  g_clear_error(&error);
  const auto second=prepared_ticket("disposable-vault",owner);
  g_cancellable_cancel(owner); // Also covers a per-task deadline race.
  g_assert_false(consume_preparation(second.c_str(),"disposable-vault",101));
  const auto cancelled=issue_preparation("disposable-vault",current_preparation_generation(),owner,&error,101);
  g_assert_true(cancelled.empty());g_assert_error(error,G_IO_ERROR,G_IO_ERROR_CANCELLED);
}
static void discard_only_revokes_its_own_preparation() {
  revoke_preparations();g_autoptr(GCancellable) owner=g_cancellable_new();
  const auto old=prepared_ticket("disposable-vault",owner);
  const auto next=prepared_ticket("disposable-vault",owner);
  discard_preparation(old.c_str());discard_preparation(old.c_str());
  discard_preparation(nullptr);discard_preparation("invalid-public-test-token");
  g_assert_false(consume_preparation(old.c_str(),"disposable-vault",101));
  g_assert_true(consume_preparation(next.c_str(),"disposable-vault",101));
  g_assert_false(g_cancellable_is_cancelled(owner));
}
static void outstanding_preparations_are_bounded() {
  revoke_preparations();g_autoptr(GCancellable) owner=g_cancellable_new();
  const auto oldest=prepared_ticket("disposable-vault",owner,100);
  for(int i=0;i<16;++i)prepared_ticket("disposable-vault",owner,101+i);
  g_assert_cmpuint(preparation_grants.size(),==,16);
  g_assert_false(consume_preparation(oldest.c_str(),"disposable-vault",120));
  revoke_preparations();g_assert_true(preparation_grants.empty());
}

int main(int argc, char** argv) {
  // Every Secret Service call in this process goes to a private disposable bus.
  g_autoptr(GTestDBus) bus=g_test_dbus_new(G_TEST_DBUS_NONE);
  g_test_dbus_up(bus);
  g_test_init(&argc, &argv, nullptr);
  g_test_add_func("/fingerprint/terminal-match-only", only_terminal_match_authorizes);
  g_test_add_func("/fingerprint/distinct-failures", rejection_and_device_failure_stay_distinct);
  g_test_add_func("/fingerprint/cancel-before-loop", cancelled_verification_context_exits_promptly);
  g_test_add_func("/native/secret-value-round-trip",secret_value_text_and_empty_round_trip);
  g_test_add_func("/native/cancel-auth-only", cancellation_selects_only_authentication_tasks);
  g_test_add_func("/native/stalled-secret-service-deadline",secret_service_stall_is_bounded_and_worker_finishes);
  g_test_add_func("/preparation/scope-single-use",preparation_is_scoped_and_single_use);
  g_test_add_func("/preparation/expiry",preparation_expires_at_120_seconds);
  g_test_add_func("/preparation/cancellation-revocation",cancellation_revokes_completed_and_late_preparations);
  g_test_add_func("/preparation/scoped-discard",discard_only_revokes_its_own_preparation);
  g_test_add_func("/preparation/bounded-memory",outstanding_preparations_are_bounded);
  const int result=g_test_run();
  g_test_dbus_down(bus);
  return result;
}
