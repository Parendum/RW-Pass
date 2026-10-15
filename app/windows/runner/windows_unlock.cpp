#include "windows_unlock.h"

#include <aclapi.h>
#include <bcrypt.h>
#include <dpapi.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <sddl.h>
#include <shlobj.h>
#include <userconsentverifierinterop.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Credentials.UI.h>

#include <atomic>
#include <cstdint>
#include <deque>
#include <filesystem>
#include <functional>
#include <map>
#include <mutex>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using Result = flutter::MethodResult<Value>;
using winrt::Windows::Foundation::AsyncStatus;
using winrt::Windows::Foundation::IAsyncInfo;
using winrt::Windows::Foundation::IAsyncOperation;
using winrt::Windows::Security::Credentials::UI::UserConsentVerificationResult;
using winrt::Windows::Security::Credentials::UI::UserConsentVerifier;
using winrt::Windows::Security::Credentials::UI::
    UserConsentVerifierAvailability;
constexpr UINT kCompleteMessage = WM_APP + 0x525;
constexpr size_t kMaxSecret = 64 * 1024;
constexpr size_t kMaxBlob = 128 * 1024;

void Wipe(std::string &value) {
  if (!value.empty())
    SecureZeroMemory(value.data(), value.size());
  value.clear();
}
struct Request {
  uint64_t id = 0;
  std::string method;
  std::string vault_id;
  std::string secret;
  ~Request() {
    Wipe(secret);
    Wipe(vault_id);
  }
};
struct Reply {
  uint64_t id;
  Value value;
  std::string code;
  std::string message;
  Reply(uint64_t token, Value data, std::string error = {},
        std::string detail = {})
      : id(token), value(std::move(data)), code(std::move(error)),
        message(std::move(detail)) {}
  ~Reply() {
    if (auto text = std::get_if<std::string>(&value))
      Wipe(*text);
  }
};
struct State {
  HWND window;
  std::mutex mutex;
  bool alive = true;
  bool auth_busy = false; // Accessed only on the window thread.
  uint64_t next_id = 1;
  std::map<uint64_t, std::unique_ptr<Result>> pending;
  std::map<uint64_t, IAsyncInfo> operations;
  std::deque<std::unique_ptr<Reply>> replies;
  explicit State(HWND hwnd) : window(hwnd) {}
  void Post(std::unique_ptr<Reply> reply) {
    std::lock_guard<std::mutex> guard(mutex);
    if (!alive)
      return;
    replies.push_back(std::move(reply));
    // No MethodResult/Flutter messenger calls are made on a worker thread.
    PostMessageW(window, kCompleteMessage, 0, 0);
  }
  void Error(uint64_t id, const char *code, const char *message) {
    Post(std::make_unique<Reply>(id, Value(), code, message));
  }
};
const Value *Argument(const Map &map, const char *name) {
  auto it = map.find(Value(name));
  return it == map.end() ? nullptr : &it->second;
}
std::string StringArgument(const Map &map, const char *name) {
  const auto *value = Argument(map, name);
  if (!value)
    throw std::invalid_argument("Missing argument");
  const auto *text = std::get_if<std::string>(value);
  if (!text)
    throw std::invalid_argument("Expected string argument");
  return *text;
}
Map Status(bool available, const std::string &label) {
  return Map{{Value("available"), Value(available)},
             {Value("label"), Value(label)},
             {Value("weak"), Value(true)}};
}
std::string AvailabilityLabel(UserConsentVerifierAvailability status) {
  switch (status) {
  case UserConsentVerifierAvailability::Available:
    return "Windows Hello (PIN, face or fingerprint) · Windows-account "
           "protection";
  case UserConsentVerifierAvailability::DeviceNotPresent:
    return "Windows Hello is unavailable on this device";
  case UserConsentVerifierAvailability::NotConfiguredForUser:
    return "Set up Windows Hello in Windows sign-in settings";
  case UserConsentVerifierAvailability::DisabledByPolicy:
    return "Windows Hello is disabled by your administrator";
  case UserConsentVerifierAvailability::DeviceBusy:
    return "Windows Hello is busy; try again";
  default:
    return "Windows Hello is unavailable";
  }
}
struct Handle {
  HANDLE value = INVALID_HANDLE_VALUE;
  explicit Handle(HANDLE h) : value(h) {}
  ~Handle() {
    if (value && value != INVALID_HANDLE_VALUE)
      CloseHandle(value);
  }
  Handle(const Handle &) = delete;
  Handle &operator=(const Handle &) = delete;
};
struct LocalBlob {
  DATA_BLOB data{};
  ~LocalBlob() {
    if (data.pbData) {
      SecureZeroMemory(data.pbData, data.cbData);
      LocalFree(data.pbData);
    }
  }
};
std::wstring HashId(const std::string &input) {
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr,
                                  0) < 0)
    throw std::runtime_error("Hash initialization failed");
  unsigned char digest[32]{};
  const auto status =
      BCryptHash(algorithm, nullptr, 0,
                 reinterpret_cast<PUCHAR>(const_cast<char *>(input.data())),
                 static_cast<ULONG>(input.size()), digest,
                 static_cast<ULONG>(sizeof(digest)));
  BCryptCloseAlgorithmProvider(algorithm, 0);
  if (status < 0)
    throw std::runtime_error("Vault identifier hashing failed");
  constexpr wchar_t hex[] = L"0123456789abcdef";
  std::wstring output;
  for (auto byte : digest) {
    output.push_back(hex[byte >> 4]);
    output.push_back(hex[byte & 15]);
  }
  SecureZeroMemory(digest, static_cast<ULONG>(sizeof(digest)));
  return output;
}
std::filesystem::path SecretPath(const std::string &id, bool create) {
  PWSTR local = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_DEFAULT,
                                  nullptr, &local)))
    throw std::runtime_error("User storage unavailable");
  std::filesystem::path folder(local);
  CoTaskMemFree(local);
  folder /= L"RWPass";
  folder /= L"UnlockSecrets";
  if (create) {
    // LocalAppData already belongs to the user; additionally remove inherited
    // access from this specific secret directory, retaining only user + SYSTEM.
    std::filesystem::create_directories(folder.parent_path());
    Handle token(nullptr);
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token.value))
      throw std::runtime_error("Current user identity unavailable");
    DWORD size = 0;
    GetTokenInformation(token.value, TokenUser, nullptr, 0, &size);
    if (!size)
      throw std::runtime_error("Current user identity unavailable");
    std::vector<BYTE> user(size);
    if (!GetTokenInformation(token.value, TokenUser, user.data(), size, &size))
      throw std::runtime_error("Current user identity unavailable");
    LPWSTR sid = nullptr;
    if (!ConvertSidToStringSidW(
            reinterpret_cast<TOKEN_USER *>(user.data())->User.Sid, &sid))
      throw std::runtime_error("Current user identity unavailable");
    const std::wstring dacl =
        L"D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;" + std::wstring(sid) + L")";
    LocalFree(sid);
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(
            dacl.c_str(), SDDL_REVISION_1, &descriptor, nullptr))
      throw std::runtime_error("Private storage permissions unavailable");
    SECURITY_ATTRIBUTES attributes{sizeof(SECURITY_ATTRIBUTES), descriptor,
                                   FALSE};
    const BOOL made = CreateDirectoryW(folder.c_str(), &attributes);
    const DWORD error = made ? ERROR_SUCCESS : GetLastError();
    const DWORD flags = GetFileAttributesW(folder.c_str());
    const bool valid = (made || error == ERROR_ALREADY_EXISTS) &&
                       flags != INVALID_FILE_ATTRIBUTES &&
                       (flags & FILE_ATTRIBUTE_DIRECTORY) &&
                       !(flags & FILE_ATTRIBUTE_REPARSE_POINT);
    BOOL present = FALSE;
    BOOL defaulted = FALSE;
    PACL acl = nullptr;
    const BOOL extracted =
        GetSecurityDescriptorDacl(descriptor, &present, &acl, &defaulted);
    Handle directory(
        valid ? CreateFileW(
                    folder.c_str(), WRITE_DAC | FILE_READ_ATTRIBUTES,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                    nullptr, OPEN_EXISTING,
                    FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
                    nullptr)
              : INVALID_HANDLE_VALUE);
    BY_HANDLE_FILE_INFORMATION info{};
    const bool safe_handle =
        directory.value != INVALID_HANDLE_VALUE &&
        GetFileInformationByHandle(directory.value, &info) &&
        !(info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT);
    const DWORD secured =
        safe_handle && extracted && present && acl
            ? SetSecurityInfo(directory.value, SE_FILE_OBJECT,
                              DACL_SECURITY_INFORMATION |
                                  PROTECTED_DACL_SECURITY_INFORMATION,
                              nullptr, nullptr, acl, nullptr)
            : ERROR_ACCESS_DENIED;
    LocalFree(descriptor);
    if (secured != ERROR_SUCCESS)
      throw std::runtime_error("Cannot secure protected storage directory");
  }
  const auto attributes = GetFileAttributesW(folder.c_str());
  if (attributes != INVALID_FILE_ATTRIBUTES &&
      (attributes & FILE_ATTRIBUTE_REPARSE_POINT))
    throw std::runtime_error("Protected storage directory cannot be a link");
  // Raw paths/identifiers never become filenames or descriptions.
  return folder / (HashId(id) + L".dpapi");
}
DATA_BLOB Entropy(std::string &value) {
  return DATA_BLOB{static_cast<DWORD>(value.size()),
                   reinterpret_cast<BYTE *>(value.data())};
}
void SaveSecret(const Request &request) {
  auto path = SecretPath(request.vault_id, true);
  // Include the identifier in DPAPI authenticated entropy to prevent blob
  // swaps.
  std::string entropy = "RW Pass Windows unlock v1:" + request.vault_id;
  auto context = Entropy(entropy);
  DATA_BLOB plaintext{
      static_cast<DWORD>(request.secret.size()),
      reinterpret_cast<BYTE *>(const_cast<char *>(request.secret.data()))};
  LocalBlob encrypted;
  const BOOL protected_ok =
      CryptProtectData(&plaintext, L"RW Pass unlock secret", &context, nullptr,
                       nullptr, CRYPTPROTECT_UI_FORBIDDEN, &encrypted.data);
  Wipe(entropy);
  if (!protected_ok)
    throw std::runtime_error("Windows encryption failed");
  unsigned char random[16]{};
  if (BCryptGenRandom(nullptr, random, static_cast<ULONG>(sizeof(random)),
                      BCRYPT_USE_SYSTEM_PREFERRED_RNG) < 0)
    throw std::runtime_error("System randomness unavailable");
  std::wstring suffix;
  constexpr wchar_t hex[] = L"0123456789abcdef";
  for (auto byte : random) {
    suffix.push_back(hex[byte >> 4]);
    suffix.push_back(hex[byte & 15]);
  }
  const auto temporary = path.wstring() + L"." + suffix + L".tmp";
  try {
    {
      Handle file(CreateFileW(
          temporary.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_NEW,
          FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_TEMPORARY, nullptr));
      if (file.value == INVALID_HANDLE_VALUE)
        throw std::runtime_error("Cannot write protected secret");
      DWORD written = 0;
      if (!WriteFile(file.value, encrypted.data.pbData, encrypted.data.cbData,
                     &written, nullptr) ||
          written != encrypted.data.cbData || !FlushFileBuffers(file.value))
        throw std::runtime_error("Protected secret write failed");
    }
    if (!MoveFileExW(temporary.c_str(), path.c_str(),
                     MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
      throw std::runtime_error("Protected secret replacement failed");
  } catch (...) {
    DeleteFileW(temporary.c_str());
    throw;
  }
}
bool HasSecret(const Request &request) {
  const auto path = SecretPath(request.vault_id, false);
  Handle file(CreateFileW(
      path.c_str(), FILE_READ_ATTRIBUTES,
      FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr,
      OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  if (file.value == INVALID_HANDLE_VALUE) {
    const auto error = GetLastError();
    if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND)
      return false;
    throw std::runtime_error("Cannot inspect protected secret metadata");
  }
  BY_HANDLE_FILE_INFORMATION info{};
  if (!GetFileInformationByHandle(file.value, &info) ||
      (info.dwFileAttributes &
       (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)))
    throw std::runtime_error("Invalid protected secret file");
  // DPAPI ciphertext has bytes even when the stored secret is empty.
  const auto size =
      (static_cast<uint64_t>(info.nFileSizeHigh) << 32) | info.nFileSizeLow;
  if (!size || size > kMaxBlob)
    throw std::runtime_error("Invalid protected secret file size");
  return true;
}
Value ReadSecret(const Request &request) {
  auto path = SecretPath(request.vault_id, false);
  Handle file(CreateFileW(
      path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
      FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, nullptr));
  if (file.value == INVALID_HANDLE_VALUE) {
    const auto error = GetLastError();
    if (error == ERROR_FILE_NOT_FOUND || error == ERROR_PATH_NOT_FOUND)
      return Value();
    throw std::runtime_error("Cannot read protected secret");
  }
  BY_HANDLE_FILE_INFORMATION info{};
  LARGE_INTEGER length{};
  if (!GetFileInformationByHandle(file.value, &info) ||
      (info.dwFileAttributes &
       (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) ||
      !GetFileSizeEx(file.value, &length) || length.QuadPart <= 0 ||
      length.QuadPart > static_cast<LONGLONG>(kMaxBlob))
    throw std::runtime_error("Invalid protected secret file");
  std::vector<BYTE> encrypted(static_cast<size_t>(length.QuadPart));
  DWORD count = 0;
  if (!ReadFile(file.value, encrypted.data(),
                static_cast<DWORD>(encrypted.size()), &count, nullptr) ||
      count != static_cast<DWORD>(encrypted.size()))
    throw std::runtime_error("Protected secret read failed");
  std::string entropy = "RW Pass Windows unlock v1:" + request.vault_id;
  auto context = Entropy(entropy);
  DATA_BLOB input{static_cast<DWORD>(encrypted.size()), encrypted.data()};
  LocalBlob plaintext;
  const BOOL decrypted_ok =
      CryptUnprotectData(&input, nullptr, &context, nullptr, nullptr,
                         CRYPTPROTECT_UI_FORBIDDEN, &plaintext.data);
  Wipe(entropy);
  if (!decrypted_ok || plaintext.data.cbData > kMaxSecret)
    throw std::runtime_error("Windows cannot decrypt the saved secret");
  if (!plaintext.data.cbData)
    return Value(std::string());
  return Value(
      std::string(reinterpret_cast<const char *>(plaintext.data.pbData),
                  plaintext.data.cbData));
}
void StorageTask(std::shared_ptr<State> state,
                 std::shared_ptr<Request> request) {
  try {
    if (request->method == "storeUnlockSecret") {
      SaveSecret(*request);
      state->Post(std::make_unique<Reply>(request->id, Value(true)));
    } else if (request->method == "hasUnlockSecret") {
      state->Post(
          std::make_unique<Reply>(request->id, Value(HasSecret(*request))));
    } else if (request->method == "readUnlockSecret") {
      state->Post(std::make_unique<Reply>(request->id, ReadSecret(*request)));
    } else {
      const auto path = SecretPath(request->vault_id, false);
      if (!DeleteFileW(path.c_str())) {
        const auto error = GetLastError();
        if (error != ERROR_FILE_NOT_FOUND && error != ERROR_PATH_NOT_FOUND)
          throw std::runtime_error("Cannot delete protected secret");
      }
      state->Post(std::make_unique<Reply>(request->id, Value(true)));
    }
  } catch (...) {
    state->Error(request->id, "secure_storage_failed",
                 "Windows protected storage is unavailable or damaged");
  }
}
void StartStorage(std::shared_ptr<State> state,
                  std::shared_ptr<Request> request) {
  try {
    std::thread(StorageTask, state, request).detach();
  } catch (...) {
    state->Error(request->id, "worker_failed",
                 "Could not start protected storage operation");
  }
}
void Authorize(std::shared_ptr<State> state, std::shared_ptr<Request> request) {
  try {
    auto interop = winrt::get_activation_factory<UserConsentVerifier,
                                                 IUserConsentVerifierInterop>();
    const winrt::hstring message =
        request->method == "readUnlockSecret"
            ? L"Unlock your RW Pass vault"
            : L"Enable Windows Hello unlock for RW Pass";
    auto operation =
        winrt::capture<IAsyncOperation<UserConsentVerificationResult>>(
            interop,
            &IUserConsentVerifierInterop::RequestVerificationForWindowAsync,
            state->window, reinterpret_cast<HSTRING>(winrt::get_abi(message)));
    state->operations.emplace(request->id, operation.as<IAsyncInfo>());
    operation.Completed([state, request](const auto &completed,
                                         AsyncStatus status) {
      try {
        if (status != AsyncStatus::Completed ||
            completed.GetResults() != UserConsentVerificationResult::Verified) {
          state->Error(request->id, "authentication_cancelled",
                       "Windows Hello verification was cancelled, unavailable "
                       "or rejected");
          return;
        }
        {
          std::lock_guard<std::mutex> guard(state->mutex);
          if (!state->alive)
            return;
        }
        // Decryption is reachable only from the Verified branch, with a fresh
        // prompt for every read.
        StartStorage(state, request);
      } catch (...) {
        state->Error(request->id, "authentication_failed",
                     "Windows Hello verification failed");
      }
    });
  } catch (...) {
    state->Error(request->id, "unsupported",
                 "Windows Hello desktop verification requires Windows 11 and a "
                 "configured sign-in method");
  }
}
} // namespace

struct WindowsUnlock::Impl {
  std::shared_ptr<State> state;
  std::unique_ptr<flutter::MethodChannel<Value>> channel;
  Impl(flutter::BinaryMessenger *messenger, HWND window)
      : state(std::make_shared<State>(window)),
        channel(std::make_unique<flutter::MethodChannel<Value>>(
            messenger, "wang.ruiz.rw_pass/platform",
            &flutter::StandardMethodCodec::GetInstance())) {
    channel->SetMethodCallHandler([this](const auto &call,
                                         std::unique_ptr<Result> result) {
      const auto &method = call.method_name();
      if (method == "autofillStatus") {
        result->Success(Value(Map{{Value("available"), Value(false)},
                                  {Value("enabled"), Value(false)}}));
        return;
      }
      if (method == "configureAutofill" || method == "publishAutofill" ||
          method == "clearAutofill") {
        result->Success(Value(false));
        return;
      }
      if (method != "biometricStatus" && method != "storeUnlockSecret" &&
          method != "readUnlockSecret" && method != "deleteUnlockSecret" &&
          method != "hasUnlockSecret") {
        result->NotImplemented();
        return;
      }
      if (state->auth_busy) {
        result->Error("busy", "A Windows Hello or secure storage operation is "
                              "already in progress");
        return;
      }
      auto request = std::make_shared<Request>();
      request->method = method;
      if (method != "biometricStatus") {
        const auto *args =
            call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
        if (!args) {
          result->Error("invalid_arguments", "Expected argument map");
          return;
        }
        try {
          request->vault_id = StringArgument(*args, "vaultId");
          if (request->vault_id.empty() || request->vault_id.size() > 8192)
            throw std::invalid_argument("Invalid vault identifier");
          if (method == "storeUnlockSecret" || method == "readUnlockSecret") {
            const auto *weak = Argument(*args, "allowWeak");
            if (!weak || !std::get_if<bool>(weak) || !std::get<bool>(*weak)) {
              result->Error("weak_storage_not_allowed",
                            "Enable Windows-account convenience unlock "
                            "explicitly before using Windows Hello");
              return;
            }
          }
          if (method == "storeUnlockSecret") {
            request->secret = StringArgument(*args, "secret");
            if (request->secret.size() > kMaxSecret)
              throw std::invalid_argument("Secret exceeds limit");
          }
        } catch (...) {
          result->Error("invalid_arguments",
                        "Invalid vault identifier or unlock secret");
          return;
        }
      }
      request->id = state->next_id++;
      state->pending.emplace(request->id, std::move(result));
      state->auth_busy = true;
      if (method == "biometricStatus") {
        try {
          // Check interop too: availability alone can report true on an
          // unsupported desktop OS.
          (void)winrt::get_activation_factory<UserConsentVerifier,
                                              IUserConsentVerifierInterop>();
          auto operation = UserConsentVerifier::CheckAvailabilityAsync();
          state->operations.emplace(request->id, operation.as<IAsyncInfo>());
          operation.Completed([current = state, request](const auto &completed,
                                                         AsyncStatus status) {
            try {
              if (status != AsyncStatus::Completed)
                throw std::runtime_error("Availability check failed");
              const auto availability = completed.GetResults();
              current->Post(std::make_unique<Reply>(
                  request->id,
                  Value(Status(availability ==
                                   UserConsentVerifierAvailability::Available,
                               AvailabilityLabel(availability)))));
            } catch (...) {
              current->Post(std::make_unique<Reply>(
                  request->id,
                  Value(Status(false, "Windows Hello is unavailable"))));
            }
          });
        } catch (...) {
          state->Post(std::make_unique<Reply>(
              request->id,
              Value(Status(
                  false, "Windows Hello desktop unlock requires Windows 11"))));
        }
      } else if (method == "deleteUnlockSecret" || method == "hasUnlockSecret")
        StartStorage(state, request);
      else
        Authorize(state, request);
    });
  }
  ~Impl() {
    channel->SetMethodCallHandler(nullptr);
    {
      std::lock_guard<std::mutex> guard(state->mutex);
      state->alive = false;
      state->replies.clear();
    }
    for (auto &entry : state->operations) {
      try {
        entry.second.Cancel();
      } catch (...) {
      }
    }
    state->operations.clear();
    state->pending.clear();
  }
  void Drain() {
    std::deque<std::unique_ptr<Reply>> replies;
    {
      std::lock_guard<std::mutex> guard(state->mutex);
      replies.swap(state->replies);
    }
    for (auto &reply : replies) {
      auto it = state->pending.find(reply->id);
      if (it == state->pending.end())
        continue;
      auto result = std::move(it->second);
      state->pending.erase(it);
      state->operations.erase(reply->id);
      state->auth_busy = false;
      if (reply->code.empty())
        result->Success(reply->value);
      else
        result->Error(reply->code, reply->message);
    }
  }
};
WindowsUnlock::WindowsUnlock(flutter::BinaryMessenger *messenger, HWND window)
    : impl_(std::make_unique<Impl>(messenger, window)) {}
WindowsUnlock::~WindowsUnlock() = default;
bool WindowsUnlock::HandleMessage(UINT message) {
  if (message != kCompleteMessage)
    return false;
  impl_->Drain();
  return true;
}
