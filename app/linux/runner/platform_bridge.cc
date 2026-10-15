#include "platform_bridge.h"
#include <libsecret/secret.h>
#include <gio/gio.h>
#include <cstring>
#include <vector>
#include <string>
#include <unordered_map>
#include <mutex>
#include <memory>
#include <cstdint>
#include <cerrno>
#include <sys/random.h>

static const SecretSchema schema = {"wang.ruiz.rw_pass.unlock", SECRET_SCHEMA_NONE,
  {{"vault", SECRET_SCHEMA_ATTRIBUTE_STRING}, {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}}, 0, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr};
static GVariant* fcall(GDBusConnection* bus, const char* path, const char* iface,
                      const char* method, GVariant* args, GCancellable* cancellable, GError** error) {
  return g_dbus_connection_call_sync(bus, "net.reactivated.Fprint", path, iface,
      method, args, nullptr, G_DBUS_CALL_FLAGS_NONE, 10000, cancellable, error);
}
static gchar* device_path(GDBusConnection* bus, GCancellable* cancellable = nullptr) {
  g_autoptr(GVariant) reply = fcall(bus, "/net/reactivated/Fprint/Manager",
      "net.reactivated.Fprint.Manager", "GetDefaultDevice", nullptr, cancellable, nullptr);
  if (!reply) return nullptr;
  const gchar* path; g_variant_get(reply, "(&o)", &path); return g_strdup(path);
}
static bool enrolled(GDBusConnection* bus, const char* path, GCancellable* cancellable = nullptr) {
  g_autoptr(GVariant) reply = fcall(bus, path, "net.reactivated.Fprint.Device",
      "ListEnrolledFingers", g_variant_new("(s)", g_get_user_name()), cancellable, nullptr);
  if (!reply) return false;
  g_autoptr(GVariant) fingers = g_variant_get_child_value(reply, 0);
  return g_variant_n_children(fingers) > 0;
}
enum class UnlockError { NoMatch = 1, Timeout, Unavailable, Busy, Failed, MissingKey, Consent, AuthorizationExpired };
static GQuark unlock_error_domain() { return g_quark_from_static_string("rw-pass-unlock-error"); }
static const char* unlock_error_code(UnlockError error) {
  switch (error) {
    case UnlockError::NoMatch: return "fingerprint_no_match";
    case UnlockError::Timeout: return "fingerprint_timeout";
    case UnlockError::Unavailable: return "fingerprint_unavailable";
    case UnlockError::Busy: return "fingerprint_busy";
    case UnlockError::MissingKey: return "unlock_key_missing";
    case UnlockError::Consent: return "weaker_unlock_disabled";
    case UnlockError::AuthorizationExpired: return "authorization_expired";
    default: return "fingerprint_failed";
  }
}
static const char* unlock_error_message(UnlockError error) {
  switch (error) {
    case UnlockError::NoMatch: return "Fingerprint not recognized. Try again.";
    case UnlockError::Timeout: return "Fingerprint verification timed out. Touch the reader and try again.";
    case UnlockError::Unavailable: return "Fingerprint reader unavailable or no finger enrolled. Use your master password.";
    case UnlockError::Busy: return "Fingerprint reader is in use by another application. Try again shortly.";
    case UnlockError::MissingKey: return "No saved unlock key for this vault. Open it with your password and enable fingerprint unlock.";
    case UnlockError::Consent: return "Enable weaker Linux fingerprint unlock in Settings first.";
    case UnlockError::AuthorizationExpired: return "Fingerprint authorization expired. Enable fingerprint unlock again and scan your finger.";
    default: return "The fingerprint reader could not complete verification. Try again or use your master password.";
  }
}
static void return_unlock_error(GTask* task, UnlockError error) {
  g_task_return_new_error(task, unlock_error_domain(), static_cast<int>(error), "%s", unlock_error_message(error));
}
static UnlockError device_error(GError* error) {
  g_autofree gchar* remote = error ? g_dbus_error_get_remote_error(error) : nullptr;
  if (g_strcmp0(remote, "net.reactivated.Fprint.Error.AlreadyInUse") == 0) return UnlockError::Busy;
  return UnlockError::Failed;
}
struct Verify { GMainLoop* loop; bool matched; UnlockError error; bool disconnected; };
static void verify_signal(GDBusConnection*, const gchar*, const gchar*, const gchar*,
                          const gchar*, GVariant* params, gpointer data) {
  auto* verify = static_cast<Verify*>(data);
  const char* status; gboolean done; g_variant_get(params, "(&sb)", &status, &done);
  if (!done) return; // Retry/poor-scan signals never authorize secret access.
  verify->matched = !strcmp(status, "verify-match");
  if (!strcmp(status, "verify-no-match")) verify->error = UnlockError::NoMatch;
  else if (!strcmp(status, "verify-disconnected")) {
    verify->error = UnlockError::Unavailable; verify->disconnected = true;
  } else verify->error = UnlockError::Failed;
  g_main_loop_quit(verify->loop);
}
// Each verification owns its bus connection/context, so cancellation closes the
// connection and fprintd releases the claim even if VerifyStop cannot be sent.
static bool authenticate(GCancellable* cancellable, UnlockError* failure) {
  *failure = UnlockError::Unavailable;
  g_autofree gchar* address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SYSTEM, cancellable, nullptr);
  g_autoptr(GDBusConnection) bus = address ? g_dbus_connection_new_for_address_sync(address,
      static_cast<GDBusConnectionFlags>(G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION),
      nullptr, cancellable, nullptr) : nullptr;
  if (!bus) return false;
  g_dbus_connection_set_exit_on_close(bus, FALSE);
  struct CloseBus { GDBusConnection* bus; ~CloseBus(){g_dbus_connection_close_sync(bus,nullptr,nullptr);} } close{bus};
  g_autofree gchar* path = device_path(bus, cancellable);
  if (!path || !enrolled(bus, path, cancellable)) return false;
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) claim = fcall(bus, path, "net.reactivated.Fprint.Device", "Claim", g_variant_new("(s)", ""), cancellable, &error);
  if (!claim) { *failure = device_error(error); return false; }
  GMainContext* context = g_main_context_new(); g_main_context_push_thread_default(context);
  Verify verify{g_main_loop_new(context, FALSE), false, UnlockError::Timeout, false};
  guint sub = g_dbus_connection_signal_subscribe(bus, "net.reactivated.Fprint", "net.reactivated.Fprint.Device", "VerifyStatus", path, nullptr, G_DBUS_SIGNAL_FLAGS_NONE, verify_signal, &verify, nullptr);
  GSource* timeout = g_timeout_source_new_seconds(30);
  g_source_set_callback(timeout, [](gpointer p)->gboolean {g_main_loop_quit(static_cast<Verify*>(p)->loop); return G_SOURCE_REMOVE;}, &verify, nullptr);
  g_source_attach(timeout, context);
  GSource* cancel = g_cancellable_source_new(cancellable);
  g_source_set_callback(cancel, G_SOURCE_FUNC(+[](GCancellable*, gpointer p)->gboolean {
      g_main_loop_quit(static_cast<Verify*>(p)->loop); return G_SOURCE_REMOVE;
    }), &verify, nullptr);
  g_source_attach(cancel, context);
  g_autoptr(GVariant) start = fcall(bus, path, "net.reactivated.Fprint.Device", "VerifyStart", g_variant_new("(s)", "any"), cancellable, &error);
  if (start && !g_cancellable_is_cancelled(cancellable)) g_main_loop_run(verify.loop);
  else verify.error = device_error(error);
  g_source_destroy(cancel); g_source_unref(cancel);
  g_source_destroy(timeout); g_source_unref(timeout);
  g_dbus_connection_signal_unsubscribe(bus, sub);
  if (!verify.disconnected && !g_cancellable_is_cancelled(cancellable)) {
    g_autoptr(GVariant) stop = fcall(bus, path, "net.reactivated.Fprint.Device", "VerifyStop", nullptr, cancellable, nullptr);
    g_autoptr(GVariant) release = fcall(bus, path, "net.reactivated.Fprint.Device", "Release", nullptr, cancellable, nullptr);
  }
  g_main_loop_unref(verify.loop); g_main_context_pop_thread_default(context); g_main_context_unref(context);
  *failure = verify.error;
  return verify.matched && !g_cancellable_is_cancelled(cancellable);
}
// Avoid a shared libsecret proxy whose signal context could belong to a finished
// worker. Each operation uses a new proxy for its complete bounded lifetime.
static SecretService* open_secret_service(GCancellable* cancellable, GError** error) {
  return secret_service_open_sync(SECRET_TYPE_SERVICE, "org.freedesktop.secrets", SECRET_SERVICE_NONE, cancellable, error);
}
struct Deadline {
  GSource* source;
  Deadline(GCancellable* cancellable, guint milliseconds) : source(g_timeout_source_new(milliseconds)) {
    g_source_set_callback(source, [](gpointer p)->gboolean {g_cancellable_cancel(G_CANCELLABLE(p));return G_SOURCE_REMOVE;},
        g_object_ref(cancellable), g_object_unref);
    g_source_attach(source, g_main_context_default());
  }
  ~Deadline(){g_source_destroy(source);g_source_unref(source);}
};
// A cancelled write may already have reached Secret Service. Remove only this
// operation's item, never a replacement created by a later request.
static void clean_cancelled_store(const char* vault, const char* label) {
  g_autoptr(GCancellable) cleanup = g_cancellable_new();
  Deadline deadline(cleanup, 5000);
  g_autoptr(SecretService) service = open_secret_service(cleanup, nullptr);
  if (!service) return;
  g_autoptr(GHashTable) attributes = secret_attributes_build(&schema, "vault", vault, nullptr);
  GList* items = secret_service_search_sync(service, &schema, attributes, SECRET_SEARCH_NONE, cleanup, nullptr);
  for (GList* item=items; item; item=item->next) {
    g_autofree gchar* current = secret_item_get_label(SECRET_ITEM(item->data));
    if (g_strcmp0(current,label)==0) secret_item_delete_sync(SECRET_ITEM(item->data),cleanup,nullptr);
  }
  g_list_free_full(items,g_object_unref);
}
// Search item attributes only, including locked items. Never unlock the keyring
// or load secret values merely to decide whether to show an unlock button.
static bool has_unlock_secret(SecretService* service, const char* vault, GCancellable* cancellable, GError** error) {
  g_autoptr(GHashTable) attributes = secret_attributes_build(&schema, "vault", vault, nullptr);
  GList* items = secret_service_search_sync(service, &schema, attributes, SECRET_SEARCH_NONE, cancellable, error);
  const bool exists = items != nullptr;
  g_list_free_full(items, g_object_unref);
  return exists;
}
static FlValue* field(FlValue* args, const char* key) {return args && fl_value_get_type(args)==FL_VALUE_TYPE_MAP ? fl_value_lookup_string(args,key) : nullptr;}
static const char* string_field(FlValue* args, const char* key) {auto* v=field(args,key); return v && fl_value_get_type(v)==FL_VALUE_TYPE_STRING ? fl_value_get_string(v) : nullptr;}
// Preparation grants contain no secret and never leave native process memory.
// The opaque bearer value comes from the OS CSPRNG, not GLib's PRNG UUID helper.
struct PreparationGrant {
  std::string vault;
  gint64 expires;
  std::shared_ptr<GCancellable> owner;
};
static std::mutex preparation_mutex;
static std::unordered_map<std::string,PreparationGrant> preparation_grants;
static uint64_t preparation_generation=0;
static constexpr gint64 preparation_lifetime=120*G_TIME_SPAN_SECOND;
static void prune_preparations(gint64 now) {
  for(auto it=preparation_grants.begin();it!=preparation_grants.end();) {
    if(now>=it->second.expires || g_cancellable_is_cancelled(it->second.owner.get())) it=preparation_grants.erase(it);
    else ++it;
  }
}
static uint64_t current_preparation_generation() {
  std::lock_guard<std::mutex> lock(preparation_mutex);return preparation_generation;
}
static void revoke_preparations() {
  std::lock_guard<std::mutex> lock(preparation_mutex);
  ++preparation_generation;preparation_grants.clear();
}
static void discard_preparation(const char* ticket) {
  if(!ticket)return;
  std::lock_guard<std::mutex> lock(preparation_mutex);preparation_grants.erase(ticket);
}
static std::string issue_preparation(const char* vault,uint64_t generation,GCancellable* cancellable,
                                     GError** error,gint64 now=g_get_monotonic_time()) {
  unsigned char random[32];size_t count=0;
  while(count<sizeof(random)) {
    if(g_cancellable_set_error_if_cancelled(cancellable,error))return {};
    const ssize_t received=getrandom(random+count,sizeof(random)-count,GRND_NONBLOCK);
    if(received<0 && errno==EINTR)continue;
    if(received<=0){g_set_error_literal(error,G_IO_ERROR,G_IO_ERROR_FAILED,"Secure authorization randomness unavailable");return {};}
    count+=static_cast<size_t>(received);
  }
  constexpr char hex[]="0123456789abcdef";
  std::string ticket;ticket.reserve(sizeof(random)*2);
  for(auto byte:random){ticket.push_back(hex[byte>>4]);ticket.push_back(hex[byte&15]);}
  std::lock_guard<std::mutex> lock(preparation_mutex);
  if(g_cancellable_set_error_if_cancelled(cancellable,error))return {};
  if(generation!=preparation_generation){g_set_error_literal(error,G_IO_ERROR,G_IO_ERROR_CANCELLED,"Fingerprint authorization cancelled");return {};}
  prune_preparations(now);
  // Bound memory even if a caller repeatedly prepares without using grants.
  if(preparation_grants.size()>=16) {
    auto oldest=preparation_grants.begin();
    for(auto it=preparation_grants.begin();it!=preparation_grants.end();++it)if(it->second.expires<oldest->second.expires)oldest=it;
    preparation_grants.erase(oldest);
  }
  const auto inserted=preparation_grants.emplace(ticket,PreparationGrant{vault,now+preparation_lifetime,
      std::shared_ptr<GCancellable>(G_CANCELLABLE(g_object_ref(cancellable)),[](GCancellable* p){g_object_unref(p);})});
  if(!inserted.second){g_set_error_literal(error,G_IO_ERROR,G_IO_ERROR_FAILED,"Secure authorization collision");return {};}
  return ticket;
}
static bool consume_preparation(const char* ticket,const char* vault,gint64 now=g_get_monotonic_time()) {
  if(!ticket)return false;
  std::lock_guard<std::mutex> lock(preparation_mutex);
  prune_preparations(now);
  auto found=preparation_grants.find(ticket);if(found==preparation_grants.end())return false;
  const bool valid=found->second.vault==vault;
  preparation_grants.erase(found); // Every use attempt is single-use, including wrong-vault attempts.
  return valid;
}
struct Operation {
  FlMethodCall* call;
  bool authentication;
  bool timed_out = false;
  uint64_t preparation_epoch = current_preparation_generation();
  GSource* deadline = nullptr;
  ~Operation(){if(deadline){g_source_destroy(deadline);g_source_unref(deadline);}g_clear_object(&call);}
};
static std::vector<GTask*> active_tasks; // Main context only.
static void cancel_biometric_operations() {
  revoke_preparations();
  for (auto* task : active_tasks) {
    auto* operation=static_cast<Operation*>(g_task_get_task_data(task));
    if(operation->authentication) g_cancellable_cancel(g_task_get_cancellable(task));
  }
}
static void worker(GTask* task, gpointer, gpointer data, GCancellable* cancellable) {
  auto* operation=static_cast<Operation*>(data);
  FlMethodCall* call=operation->call; const char* method=fl_method_call_get_name(call);
  FlValue* args=fl_method_call_get_args(call); FlValue* value=nullptr;
  const char* vault=string_field(args,"vaultId");
  if (!strcmp(method,"biometricStatus")) {
    g_autoptr(GDBusConnection) bus=g_bus_get_sync(G_BUS_TYPE_SYSTEM,cancellable,nullptr);
    g_autofree gchar* path=bus?device_path(bus,cancellable):nullptr;
    g_autoptr(SecretService) service=open_secret_service(cancellable,nullptr);
    value=fl_value_new_map();
    fl_value_set_string_take(value,"available",fl_value_new_bool(bus && path && service && enrolled(bus,path,cancellable)));
    fl_value_set_string_take(value,"label",fl_value_new_string("Fingerprint (fprintd + Secret Service; weaker protection)"));
    fl_value_set_string_take(value,"weak",fl_value_new_bool(TRUE));
    fl_value_set_string_take(value,"prepareUnlockSecret",fl_value_new_bool(TRUE));
  } else if (!strcmp(method,"autofillStatus")) {
    value=fl_value_new_map(); fl_value_set_string_take(value,"available",fl_value_new_bool(FALSE)); fl_value_set_string_take(value,"enabled",fl_value_new_bool(FALSE));
  } else if (!strcmp(method,"configureAutofill") || !strcmp(method,"publishAutofill") || !strcmp(method,"clearAutofill")) {
    value=fl_value_new_bool(FALSE);
  } else if (!vault || !*vault) {
    g_task_return_new_error(task,G_IO_ERROR,G_IO_ERROR_INVALID_ARGUMENT,"A vault identifier is required"); return;
  } else if (!strcmp(method,"hasUnlockSecret")) {
    g_autoptr(GError) error=nullptr;
    g_autoptr(SecretService) service=open_secret_service(cancellable,&error);
    if(error){g_task_return_error(task,g_steal_pointer(&error));return;}
    const bool exists=service && has_unlock_secret(service,vault,cancellable,&error);
    if (error) {g_task_return_error(task,g_steal_pointer(&error)); return;}
    value=fl_value_new_bool(exists);
  } else if (!strcmp(method,"deleteUnlockSecret")) {
    g_autoptr(GError) error=nullptr;
    g_autoptr(SecretService) service=open_secret_service(cancellable,&error);
    if(error){g_task_return_error(task,g_steal_pointer(&error));return;}
    g_autoptr(GHashTable) attributes=secret_attributes_build(&schema,"vault",vault,nullptr);
    bool ok=service && secret_service_clear_sync(service,&schema,attributes,cancellable,&error);
    if (error) {g_task_return_error(task,g_steal_pointer(&error)); return;} value=fl_value_new_bool(ok);
  } else if (!strcmp(method,"storeUnlockSecret") || !strcmp(method,"readUnlockSecret") || !strcmp(method,"prepareUnlockSecret")) {
    auto* weak=field(args,"allowWeak");
    if (!weak || fl_value_get_type(weak)!=FL_VALUE_TYPE_BOOL || !fl_value_get_bool(weak)) {
      return_unlock_error(task, UnlockError::Consent); return;
    }
    static GMutex credential_mutex;
    if(!g_mutex_trylock(&credential_mutex)){return_unlock_error(task,UnlockError::Busy);return;}
    struct Unlock {GMutex* mutex;~Unlock(){g_mutex_unlock(mutex);}} unlock{&credential_mutex};
    g_autoptr(GError) error=nullptr;
    g_autoptr(SecretService) service=nullptr;
    if (!strcmp(method,"readUnlockSecret")) {
      service=open_secret_service(cancellable,&error);
      if(error){g_task_return_error(task,g_steal_pointer(&error));return;}
      const bool exists=service && has_unlock_secret(service,vault,cancellable,&error);
      if(error){g_task_return_error(task,g_steal_pointer(&error));return;}
      if(!exists){return_unlock_error(task,UnlockError::MissingKey);return;}
    } else if (!strcmp(method,"storeUnlockSecret") && !string_field(args,"secret")) {
      g_task_return_new_error(task,G_IO_ERROR,G_IO_ERROR_INVALID_ARGUMENT,"Missing secret"); return;
    }
    // Supplying an authorization is an explicit prepared flow. Never silently
    // fall back to scanning when its grant is invalid, expired or already used.
    const bool prepared_store=!strcmp(method,"storeUnlockSecret") && field(args,"authorization");
    if(prepared_store) {
      if(!consume_preparation(string_field(args,"authorization"),vault)) {
        return_unlock_error(task,UnlockError::AuthorizationExpired);return;
      }
    } else {
      UnlockError failure=UnlockError::Failed;
      if (!authenticate(cancellable,&failure)) {
        if(g_task_return_error_if_cancelled(task))return;
        return_unlock_error(task,failure);return;
      }
    }
    if(g_task_return_error_if_cancelled(task))return;
    if(!strcmp(method,"prepareUnlockSecret")) {
      const std::string ticket=issue_preparation(vault,operation->preparation_epoch,cancellable,&error);
      if(error){g_task_return_error(task,g_steal_pointer(&error));return;}
      value=fl_value_new_string(ticket.c_str());
      g_task_return_pointer(task,value,reinterpret_cast<GDestroyNotify>(fl_value_unref));return;
    }
    if(!service) service=open_secret_service(cancellable,&error);
    if(error){g_task_return_error(task,g_steal_pointer(&error));return;}
    if(g_task_return_error_if_cancelled(task))return;
    if(!service){g_task_return_new_error(task,G_IO_ERROR,G_IO_ERROR_FAILED,"Secret Service unavailable");return;}
    g_autoptr(GHashTable) attributes=secret_attributes_build(&schema,"vault",vault,nullptr);
    if (!strcmp(method,"storeUnlockSecret")) {
      const char* secret=string_field(args,"secret");
      if (!secret) {g_task_return_new_error(task,G_IO_ERROR,G_IO_ERROR_INVALID_ARGUMENT,"Missing secret"); return;}
      g_autofree gchar* nonce=g_uuid_string_random();
      g_autofree gchar* label=g_strdup_printf("RW Pass vault unlock (%s)",nonce);
      g_autoptr(SecretValue) stored=secret_value_new(secret,-1,"text/plain");
      if(g_task_return_error_if_cancelled(task))return;
      bool ok=secret_service_store_sync(service,&schema,attributes,SECRET_COLLECTION_DEFAULT,label,stored,cancellable,&error);
      if(g_cancellable_is_cancelled(cancellable)){
        clean_cancelled_store(vault,label);
        if(error)g_clear_error(&error);
        g_task_return_error_if_cancelled(task);return;
      }
      value=fl_value_new_bool(ok);
    } else {
      g_autoptr(SecretValue) stored=secret_service_lookup_sync(service,&schema,attributes,cancellable,&error);
      const gchar* secret=stored?secret_value_get_text(stored):nullptr;
      if (!secret && !error) {return_unlock_error(task,UnlockError::MissingKey);return;}
      value=secret?fl_value_new_string(secret):fl_value_new_null();
    }
    if(error){if(value)fl_value_unref(value);g_task_return_error(task,g_steal_pointer(&error));return;}
  } else {g_task_return_new_error(task,G_IO_ERROR,G_IO_ERROR_NOT_SUPPORTED,"Unsupported platform method"); return;}
  g_task_return_pointer(task,value,reinterpret_cast<GDestroyNotify>(fl_value_unref));
}
static void completed(GObject*,GAsyncResult* result,gpointer) {
  auto* task=G_TASK(result); auto* operation=static_cast<Operation*>(g_task_get_task_data(task));
  if(operation->deadline){g_source_destroy(operation->deadline);g_source_unref(operation->deadline);operation->deadline=nullptr;}
  for(auto it=active_tasks.begin();it!=active_tasks.end();++it){if(*it==task){active_tasks.erase(it);g_object_unref(task);break;}}
  g_autoptr(GError) error=nullptr;
  FlValue* value=static_cast<FlValue*>(g_task_propagate_pointer(task,&error));
  if(error) {
    const char* code=operation->timed_out ? "platform_timeout" :
        (g_error_matches(error,G_IO_ERROR,G_IO_ERROR_CANCELLED) ? "authentication_cancelled" :
        (error->domain==unlock_error_domain() ? unlock_error_code(static_cast<UnlockError>(error->code)) : "platform_error"));
    const char* message=operation->timed_out ? "The system's fingerprint or secure storage service timed out. Try again or use your master password." : error->message;
    fl_method_call_respond_error(operation->call,code,message,nullptr,nullptr);
  }
  else {fl_method_call_respond_success(operation->call,value,nullptr); if(value)fl_value_unref(value);}
}
static void attach_deadline(GTask* task, guint milliseconds) {
  auto* operation=static_cast<Operation*>(g_task_get_task_data(task));
  operation->deadline=g_timeout_source_new(milliseconds);
  g_source_set_callback(operation->deadline,[](gpointer p)->gboolean {
    auto* task=G_TASK(p);static_cast<Operation*>(g_task_get_task_data(task))->timed_out=true;
    g_cancellable_cancel(g_task_get_cancellable(task));return G_SOURCE_REMOVE;
  },g_object_ref(task),g_object_unref);
  g_source_attach(operation->deadline,g_task_get_context(task));
}
static void handle(FlMethodChannel*,FlMethodCall* call,gpointer) {
  const char* method=fl_method_call_get_name(call);
  if(!strcmp(method,"discardUnlockPreparation")){
    discard_preparation(string_field(fl_method_call_get_args(call),"authorization"));
    g_autoptr(FlValue) value=fl_value_new_bool(TRUE);
    fl_method_call_respond_success(call,value,nullptr);return;
  }
  if(!strcmp(method,"cancelBiometricOperation")){
    cancel_biometric_operations();
    g_autoptr(FlValue) value=fl_value_new_bool(TRUE);
    fl_method_call_respond_success(call,value,nullptr);return;
  }
  g_autoptr(GCancellable) cancellable=g_cancellable_new();
  GTask* task=g_task_new(nullptr,cancellable,completed,nullptr);
  auto* operation=new Operation{FL_METHOD_CALL(g_object_ref(call)),
      !strcmp(method,"storeUnlockSecret") || !strcmp(method,"readUnlockSecret") || !strcmp(method,"prepareUnlockSecret")};
  g_task_set_task_data(task,operation,[](gpointer p){delete static_cast<Operation*>(p);});
  g_task_set_return_on_cancel(task,TRUE);
  active_tasks.push_back(G_TASK(g_object_ref(task)));
  attach_deadline(task,operation->authentication?45000:5000);
  g_task_run_in_thread(task,worker);g_object_unref(task);
}
void rw_platform_register(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec=fl_standard_method_codec_new();
  FlMethodChannel* channel=fl_method_channel_new(messenger,"wang.ruiz.rw_pass/platform",FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel,handle,nullptr,nullptr); g_object_unref(channel);
}
