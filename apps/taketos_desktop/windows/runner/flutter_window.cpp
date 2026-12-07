#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <algorithm>
#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {
constexpr UINT kTrayCallback = WM_APP + 32;
constexpr UINT kExitApplication = WM_APP + 33;
constexpr UINT kOpenWindow = 1;
constexpr UINT kOpenHistory = 2;
constexpr UINT kQuit = 3;

NOTIFYICONDATAW TrayData(HWND window) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(data);
  data.hWnd = window;
  data.uID = 1;
  return data;
}
}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  tray_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "taketos/tray",
          &flutter::StandardMethodCodec::GetInstance());
  tray_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        if (call.method_name() == "exit") {
          result->Success();
          PostMessageW(GetHandle(), kExitApplication, 0, 0);
        } else if (call.method_name() == "notify") {
          if (const auto* text = std::get_if<std::string>(call.arguments())) {
            NotifyTransfer(GetHandle(), *text);
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon(GetHandle());
  tray_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (taskbar_created_ && message == taskbar_created_) {
    tray_icon_ = false;
    if (background_ && !AddTrayIcon(hwnd)) RestoreWindow(hwnd, false);
    return 0;
  }
  switch (message) {
    case kTakeTosActivate:
      RestoreWindow(hwnd, false);
      return 0;
    case WM_CLOSE:
      if (AddTrayIcon(hwnd)) {
        background_ = true;
        ShowWindow(hwnd, SW_HIDE);
      } else if (tray_channel_) {
        tray_channel_->InvokeMethod("requestQuit", nullptr);
      }
      return 0;
    case kExitApplication:
      DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      RemoveTrayIcon(hwnd);
      break;
    case kTrayCallback:
      switch (LOWORD(lparam)) {
        case NIN_SELECT:
        case NIN_KEYSELECT:
        case WM_LBUTTONUP:
          RestoreWindow(hwnd, false);
          break;
        case NIN_BALLOONUSERCLICK:
          RestoreWindow(hwnd, true);
          break;
        case WM_CONTEXTMENU:
        case WM_RBUTTONUP:
          ShowTrayMenu(hwnd);
          break;
      }
      return 0;
  }
  if (message == WM_GETMINMAXINFO) {
    const UINT window_dpi = ::GetDpiForWindow(hwnd);
    const UINT dpi = window_dpi ? window_dpi : USER_DEFAULT_SCREEN_DPI;
    const auto style = static_cast<DWORD>(::GetWindowLongPtr(hwnd, GWL_STYLE));
    const auto ex_style =
        static_cast<DWORD>(::GetWindowLongPtr(hwnd, GWL_EXSTYLE));
    const RECT bounds =
        MinimumWindowBounds(dpi, style, ::GetMenu(hwnd) != nullptr, ex_style);
    auto* limits = reinterpret_cast<MINMAXINFO*>(lparam);
    limits->ptMinTrackSize.x =
        (std::max)(limits->ptMinTrackSize.x, bounds.right - bounds.left);
    limits->ptMinTrackSize.y =
        (std::max)(limits->ptMinTrackSize.y, bounds.bottom - bounds.top);
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}


bool FlutterWindow::AddTrayIcon(HWND window) {
  if (tray_icon_) return true;
  auto data = TrayData(window);
  data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayCallback;
  data.hIcon = reinterpret_cast<HICON>(GetClassLongPtrW(window, GCLP_HICONSM));
  if (!data.hIcon) {
    data.hIcon = LoadIconW(GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON));
  }
  wcscpy_s(data.szTip, L"TakeTOS");
  tray_icon_ = Shell_NotifyIconW(NIM_ADD, &data) != FALSE;
  if (tray_icon_) {
    data.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &data);
  }
  return tray_icon_;
}

void FlutterWindow::RemoveTrayIcon(HWND window) {
  if (!tray_icon_ || !window) return;
  auto data = TrayData(window);
  Shell_NotifyIconW(NIM_DELETE, &data);
  tray_icon_ = false;
}

void FlutterWindow::RestoreWindow(HWND window, bool history) {
  background_ = false;
  RemoveTrayIcon(window);
  ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window);
  if (history && tray_channel_) {
    tray_channel_->InvokeMethod("openHistory", nullptr);
  }
}

void FlutterWindow::ShowTrayMenu(HWND window) {
  HMENU menu = CreatePopupMenu();
  if (!menu) return;
  AppendMenuW(menu, MF_STRING, kOpenWindow, L"\u6253\u5f00 TakeTOS");
  AppendMenuW(menu, MF_STRING, kOpenHistory, L"\u4f20\u8f93\u5386\u53f2");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kQuit, L"\u9000\u51fa TakeTOS");
  POINT point{};
  GetCursorPos(&point);
  SetForegroundWindow(window);
  const auto action = TrackPopupMenu(
      menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
      point.x, point.y, 0, window, nullptr);
  DestroyMenu(menu);
  PostMessageW(window, WM_NULL, 0, 0);
  if (action == kOpenWindow || action == kOpenHistory) {
    RestoreWindow(window, action == kOpenHistory);
  } else if (action == kQuit && tray_channel_) {
    // Show any exit confirmation in the foreground.
    RestoreWindow(window, false);
    tray_channel_->InvokeMethod("requestQuit", nullptr);
  }
}

void FlutterWindow::NotifyTransfer(HWND window, const std::string& text) {
  if (!background_ || !tray_icon_ || text.empty()) return;
  auto data = TrayData(window);
  data.uFlags = NIF_INFO;
  data.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  wcscpy_s(data.szInfoTitle, L"TakeTOS");
  const int size = static_cast<int>(text.size());
  const int width = MultiByteToWideChar(CP_UTF8, 0, text.data(), size, nullptr, 0);
  if (width <= 0) return;
  std::wstring message(static_cast<size_t>(width), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.data(), size, message.data(), width);
  wcsncpy_s(data.szInfo, message.c_str(), _TRUNCATE);
  Shell_NotifyIconW(NIM_MODIFY, &data);
}
