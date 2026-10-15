#include "desktop_tray.h"
#include "resource.h"
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <windowsx.h>

namespace {
constexpr UINT kTrayMessage = WM_APP + 0x2a1;
constexpr UINT kExitMessage = WM_APP + 0x2a2;
constexpr UINT kIconId = 1;
using Value = flutter::EncodableValue;
NOTIFYICONDATAW IconData(HWND window) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = kIconId;
  data.uCallbackMessage = kTrayMessage;
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  data.hIcon = static_cast<HICON>(
      LoadImageW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
                 IMAGE_ICON, 0, 0, LR_DEFAULTSIZE | LR_SHARED));
  wcscpy_s(data.szTip, L"RW Pass");
  return data;
}
} // namespace
DesktopTray::DesktopTray(flutter::BinaryMessenger *messenger, HWND window)
    : window_(window),
      taskbar_created_(RegisterWindowMessageW(L"TaskbarCreated")) {
  channel_ = std::make_unique<flutter::MethodChannel<Value>>(
      messenger, "rw_pass/desktop",
      flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<Value> &call,
             std::unique_ptr<flutter::MethodResult<Value>> result) {
        if (call.method_name() == "configure") {
          close_to_tray_ = true;
          if (call.arguments())
            if (auto args =
                    std::get_if<flutter::EncodableMap>(call.arguments())) {
              auto it = args->find(Value("closeToTray"));
              if (it != args->end())
                if (auto enabled = std::get_if<bool>(&it->second))
                  close_to_tray_ = *enabled;
            }
          if (close_to_tray_)
            AddIcon();
          else {
            RemoveIcon();
            Show();
          }
        } else if (call.method_name() == "show")
          Show();
        else if (call.method_name() == "quit") {
          exiting_ = true;
          PostMessageW(window_, kExitMessage, 0, 0);
        } else {
          result->NotImplemented();
          return;
        }
        result->Success(Value(true));
      });
  AddIcon();
}
DesktopTray::~DesktopTray() {
  *alive_ = false;
  channel_->SetMethodCallHandler(nullptr);
  RemoveIcon();
}
void DesktopTray::AddIcon() {
  if (icon_available_)
    return;
  auto data = IconData(window_);
  icon_available_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
  if (icon_available_) {
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
  }
  // Explorer may restart while the window is hidden.
  if (!icon_available_ && !IsWindowVisible(window_))
    Show();
}
void DesktopTray::RemoveIcon() {
  if (!icon_available_)
    return;
  auto data = IconData(window_);
  Shell_NotifyIconW(NIM_DELETE, &data);
  icon_available_ = false;
}
void DesktopTray::Show() {
  ShowWindow(window_, IsIconic(window_) ? SW_RESTORE : SW_SHOW);
  BringWindowToTop(window_);
  SetForegroundWindow(window_);
}
void DesktopTray::RequestQuit() {
  Show();
  if (quit_pending_)
    return;
  quit_pending_ = true;
  auto alive = alive_;
  auto reset = [this, alive]() {
    if (*alive)
      quit_pending_ = false;
  };
  channel_->InvokeMethod(
      "quit", nullptr,
      std::make_unique<flutter::MethodResultFunctions<Value>>(
          [reset](const Value *) { reset(); },
          [reset](const std::string &, const std::string &, const Value *) {
            reset();
          },
          reset));
}
void DesktopTray::Menu() {
  SetForegroundWindow(window_);
  HMENU menu = CreatePopupMenu();
  if (!menu)
    return;
  AppendMenuW(menu, MF_STRING, 1, L"Show RW Pass");
  AppendMenuW(menu, MF_STRING, 2, L"Lock");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, 3, L"Quit");
  POINT point{};
  GetCursorPos(&point);
  const UINT selected =
      TrackPopupMenuEx(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                       point.x, point.y, window_, nullptr);
  DestroyMenu(menu);
  PostMessageW(window_, WM_NULL, 0, 0);
  if (selected == 1)
    Show();
  else if (selected == 2) {
    channel_->InvokeMethod("lock", nullptr);
  } else if (selected == 3)
    RequestQuit();
}
bool DesktopTray::HandleMessage(UINT message, WPARAM wparam, LPARAM lparam,
                                LRESULT *result) {
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    icon_available_ = false;
    if (close_to_tray_)
      AddIcon();
    *result = 0;
    return true;
  }
  if (message == kExitMessage) {
    RemoveIcon();
    DestroyWindow(window_);
    *result = 0;
    return true;
  }
  if (message == WM_CLOSE && !exiting_) {
    if (close_to_tray_)
      ShowWindow(window_, icon_available_ ? SW_HIDE : SW_MINIMIZE);
    else
      RequestQuit();
    *result = 0;
    return true;
  }
  if (message == WM_ENDSESSION) {
    if (wparam)
      exiting_ = true;
    return false;
  }
  if (message == kTrayMessage) {
    const UINT action = LOWORD(lparam);
    if (action == WM_CONTEXTMENU || action == WM_RBUTTONUP)
      Menu();
    else if (action == NIN_SELECT || action == NIN_KEYSELECT ||
             action == WM_LBUTTONDBLCLK)
      Show();
    *result = 0;
    return true;
  }
  return false;
}
