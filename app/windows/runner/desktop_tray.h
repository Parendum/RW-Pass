#ifndef RW_PASS_DESKTOP_TRAY_H_
#define RW_PASS_DESKTOP_TRAY_H_
#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <memory>
#include <windows.h>

class DesktopTray {
public:
  DesktopTray(flutter::BinaryMessenger *messenger, HWND window);
  ~DesktopTray();
  bool HandleMessage(UINT message, WPARAM wparam, LPARAM lparam,
                     LRESULT *result);

private:
  void Show();
  void RequestQuit();
  void AddIcon();
  void RemoveIcon();
  void Menu();
  HWND window_;
  bool close_to_tray_ = true;
  bool icon_available_ = false;
  bool quit_pending_ = false;
  bool exiting_ = false;
  UINT taskbar_created_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  // Completion callbacks cannot dereference a destroyed runner.
  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);
};
#endif
