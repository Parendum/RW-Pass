#ifndef RUNNER_WINDOWS_UNLOCK_H_
#define RUNNER_WINDOWS_UNLOCK_H_
#include <flutter/binary_messenger.h>
#include <memory>
#include <windows.h>

// Windows-account DPAPI storage + app-enforced Windows Hello verification.
// Deliberately reported as weak: true; it is not a hardware-gated key unwrap.
class WindowsUnlock {
public:
  WindowsUnlock(flutter::BinaryMessenger *messenger, HWND window);
  ~WindowsUnlock();
  bool HandleMessage(UINT message);

private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};
#endif
