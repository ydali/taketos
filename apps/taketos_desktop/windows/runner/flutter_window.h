#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"

inline constexpr UINT kTakeTosActivate = WM_APP + 31;

// Hosts Flutter and the Windows notification-area icon.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  bool AddTrayIcon(HWND window);
  void RemoveTrayIcon(HWND window);
  void RestoreWindow(HWND window, bool history);
  void ShowTrayMenu(HWND window);
  void NotifyTransfer(HWND window, const std::string& text);

  UINT taskbar_created_ = 0;
  bool background_ = false;
  bool tray_icon_ = false;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> tray_channel_;

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
