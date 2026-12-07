#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shlobj.h>

#include <filesystem>
#include <memory>

#include "flutter_window.h"
#include "utils.h"

namespace {

using Handle = std::unique_ptr<void, decltype(&CloseHandle)>;
constexpr wchar_t kSessionLock[] = L"Local\\TakeTOS.Desktop.Instance";
constexpr wchar_t kLegacyClass[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

bool ActivateExistingWindow(bool wait) {
  const int attempts = wait ? 80 : 1;
  for (int attempt = 0; attempt < attempts; ++attempt) {
    if (HWND window = FindWindowW(kTakeTosWindowClass, L"TakeTOS")) {
      DWORD owner = 0;
      GetWindowThreadProcessId(window, &owner);
      AllowSetForegroundWindow(owner);
      if (PostMessageW(window, kTakeTosActivate, 0, 0)) {
        return true;
      }
      FlashWindow(window, TRUE);
      return true;
    }
    if (HWND window = FindWindowW(kLegacyClass, L"TakeTOS")) {
      ShowWindowAsync(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
      SetForegroundWindow(window);
      return true;
    }
    if (attempt + 1 < attempts) Sleep(50);
  }
  return false;
}

HANDLE LockUserData(DWORD& error) {
  // The lock lives outside the executable directory, in the same per-user
  // location as the transfer database. Windows releases it on process exit.
  PWSTR location = nullptr;
  if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &location))) {
    error = ERROR_PATH_NOT_FOUND;
    return nullptr;
  }
  std::filesystem::path folder(location);
  CoTaskMemFree(location);
  folder /= L"com.taketos";
  folder /= L"TakeTOS";
  std::error_code directory_error;
  std::filesystem::create_directories(folder, directory_error);
  if (directory_error) {
    error = ERROR_PATH_NOT_FOUND;
    return nullptr;
  }
  const auto path = folder / L"instance.lock";
  HANDLE lock = CreateFileW(path.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                            nullptr, OPEN_ALWAYS, FILE_ATTRIBUTE_HIDDEN, nullptr);
  if (lock == INVALID_HANDLE_VALUE) {
    error = GetLastError();
    return nullptr;
  }
  error = ERROR_SUCCESS;
  return lock;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Keep the 0.1.14 mutex name so a second EXE also recognizes that release.
  SetLastError(ERROR_SUCCESS);
  HANDLE session = CreateMutexExW(nullptr, kSessionLock, 0, SYNCHRONIZE);
  const DWORD session_error = GetLastError();
  Handle session_lock(session, CloseHandle);
  if (session_error == ERROR_ALREADY_EXISTS ||
      (!session_lock && session_error == ERROR_ACCESS_DENIED)) {
    return ActivateExistingWindow(true) ? EXIT_SUCCESS : EXIT_FAILURE;
  }
  if (!session_lock) return EXIT_FAILURE;

  // Older ZIPs created a window without taking a lock.
  if (FindWindowW(kLegacyClass, L"TakeTOS") && ActivateExistingWindow(false)) {
    return EXIT_SUCCESS;
  }

  DWORD user_lock_error = ERROR_SUCCESS;
  Handle user_lock(LockUserData(user_lock_error), CloseHandle);
  if (!user_lock && user_lock_error == ERROR_SHARING_VIOLATION) {
    if (!ActivateExistingWindow(false)) {
      MessageBoxW(nullptr,
                  L"TakeTOS \u5df2\u5728\u53e6\u4e00\u4e2a Windows \u4f1a\u8bdd\u4e2d\u8fd0\u884c\u3002",
                  L"TakeTOS", MB_OK | MB_ICONINFORMATION);
    }
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"TakeTOS", size)) {
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
