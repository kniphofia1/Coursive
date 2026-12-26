#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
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

  // Let an open canvas handle the link, keeping its reader and edits alive.
  if (command_line_arguments.size() == 1) {
    const auto& url = command_line_arguments.front();
    if (IsCoursiveLink(url)) {
      HWND prior = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Coursive");
      if (prior) {
        DWORD pid = 0;
        ::GetWindowThreadProcessId(prior, &pid);
        HANDLE process = ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
        wchar_t own_path[MAX_PATH], other_path[MAX_PATH];
        DWORD length = MAX_PATH;
        bool same = process && ::GetModuleFileNameW(nullptr, own_path, MAX_PATH) > 0 &&
            ::QueryFullProcessImageNameW(process, 0, other_path, &length) &&
            ::CompareStringOrdinal(own_path, -1, other_path, -1, TRUE) == CSTR_EQUAL;
        if (process) ::CloseHandle(process);
        if (same) {
          COPYDATASTRUCT data{0x4355524C, static_cast<DWORD>(url.size()),
                              const_cast<char*>(url.data())};
          DWORD_PTR received = 0;
          if (::SendMessageTimeoutW(prior, WM_COPYDATA, 0,
                  reinterpret_cast<LPARAM>(&data), SMTO_ABORTIFHUNG, 1500, &received) && received) {
            ::CoUninitialize();
            return EXIT_SUCCESS;
          }
        }
      }
    }
  }
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Coursive", origin, size)) {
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
