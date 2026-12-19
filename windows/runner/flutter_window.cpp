#include "flutter_window.h"

#include <shellapi.h>

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <optional>
#include <string>
#include <vector>

#include "desktop_multi_window/desktop_multi_window_plugin.h"
#include "flutter/generated_plugin_registrant.h"
#include "process_job.h"

namespace {

// MISA-04-02 Windows local notifications via tray balloon (no extra plugin).
constexpr UINT kTrayCallbackMessage = WM_APP + 0x51;
constexpr UINT kTrayIconId = 1;

std::wstring WidenUtf8(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                                         static_cast<int>(text.size()),
                                         nullptr, 0);
  if (size <= 0) return std::wstring();
  std::wstring out(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, text.data(),
                        static_cast<int>(text.size()), out.data(), size);
  return out;
}

void EnsureTrayIcon(HWND hwnd, bool* ready) {
  if (*ready) return;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(NOTIFYICONDATAW);
  data.hWnd = hwnd;
  data.uID = kTrayIconId;
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = ::LoadIconW(nullptr, IDI_APPLICATION);
  wcscpy_s(data.szTip, L"MisaTV");
  if (::Shell_NotifyIconW(NIM_ADD, &data) != FALSE) {
    *ready = true;
  }
}

void RemoveTrayIcon(HWND hwnd, bool* ready) {
  if (!*ready) return;
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(NOTIFYICONDATAW);
  data.hWnd = hwnd;
  data.uID = kTrayIconId;
  ::Shell_NotifyIconW(NIM_DELETE, &data);
  *ready = false;
}

bool ShowBalloon(HWND hwnd, const std::wstring& title,
                 const std::wstring& body) {
  NOTIFYICONDATAW data{};
  data.cbSize = sizeof(NOTIFYICONDATAW);
  data.hWnd = hwnd;
  data.uID = kTrayIconId;
  data.uFlags = NIF_INFO;
  wcsncpy_s(data.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(data.szInfo, body.c_str(), _TRUNCATE);
  data.dwInfoFlags = NIIF_INFO;
  data.uTimeout = 10000;
  return ::Shell_NotifyIconW(NIM_MODIFY, &data) != FALSE;
}

std::string MapString(const flutter::EncodableMap* args, const char* key) {
  if (args == nullptr) return std::string();
  auto it = args->find(flutter::EncodableValue(key));
  if (it == args->end()) return std::string();
  const auto* value = std::get_if<std::string>(&it->second);
  return value == nullptr ? std::string() : *value;
}

// Child windows (standalone player) run on separate engines, so each one
// needs its own process-job channel. The handlers must outlive the engines.
std::vector<std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>>
    g_child_process_job_channels;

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
  process_job_channel_ =
      RegisterProcessJobChannel(flutter_controller_->engine()->messenger());
  notification_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "misatv/notifications",
          &flutter::StandardMethodCodec::GetInstance());
  notification_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string method = call.method_name();
        if (method == "permission" || method == "supportsBackground") {
          // Tray balloons need no OS permission and cannot deliver after exit.
          result->Success(
              flutter::EncodableValue(method == "permission"));
          return;
        }
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (method == "show") {
          const std::string id = MapString(args, "id");
          const std::string title = MapString(args, "title");
          const std::string body = MapString(args, "body");
          if (title.empty() && body.empty()) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          EnsureTrayIcon(GetHandle(), &tray_icon_ready_);
          if (!tray_icon_ready_) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          const bool shown =
              ShowBalloon(GetHandle(), WidenUtf8(title), WidenUtf8(body));
          // Only a balloon that is actually visible may become a click target.
          // Keep all shown ids: if a second notification replaces the balloon,
          // clicking must not be mapped to the last shown episode blindly.
          if (shown && !id.empty()) {
            notification_ids_.erase(
                std::remove(notification_ids_.begin(), notification_ids_.end(),
                            id),
                notification_ids_.end());
            notification_ids_.push_back(id);
            if (notification_ids_.size() > 8) {
              notification_ids_.erase(notification_ids_.begin());
            }
          }
          result->Success(flutter::EncodableValue(shown));
          return;
        }
        if (method == "cancelAll") {
          RemoveTrayIcon(GetHandle(), &tray_icon_ready_);
          notification_ids_.clear();
          result->Success();
          return;
        }
        if (method == "cancel") {
          // Per-id cancel: leave the visible balloon alone when it belongs to
          // another notification; Windows only keeps one balloon at a time.
          bool matches_active = false;
          if (args != nullptr) {
            const auto ids_it = args->find(flutter::EncodableValue("ids"));
            if (ids_it != args->end()) {
              if (const auto* ids =
                      std::get_if<flutter::EncodableList>(&ids_it->second)) {
                for (const auto& item : *ids) {
                  if (const auto* value = std::get_if<std::string>(&item)) {
                    if (!notification_ids_.empty() &&
                        *value == notification_ids_.back()) {
                      matches_active = true;
                    }
                    notification_ids_.erase(
                        std::remove(notification_ids_.begin(),
                                    notification_ids_.end(), *value),
                        notification_ids_.end());
                  }
                }
              }
            }
          }
          if (!matches_active) {
            result->Success();
            return;
          }
          RemoveTrayIcon(GetHandle(), &tray_icon_ready_);
          notification_ids_.clear();
          result->Success();
          return;
        }
        result->NotImplemented();
      });
  // Child windows (standalone player) own a separate Flutter engine: desktop
  // plugins must be registered per engine, otherwise fvp / window_manager /
  // video output are unavailable in the child window.
  DesktopMultiWindowSetWindowCreatedCallback([](void* controller) {
    auto* flutter_view_controller =
        reinterpret_cast<flutter::FlutterViewController*>(controller);
    auto* registry = flutter_view_controller->engine();
    RegisterPlugins(registry);
    g_child_process_job_channels.push_back(
        RegisterProcessJobChannel(registry->messenger()));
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
  RemoveTrayIcon(GetHandle(), &tray_icon_ready_);
  notification_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // WM_CLOSE / WM_TIMER are handled before the Flutter dispatch below: with
  // window_manager's "prevent close" the plugin consumes WM_CLOSE (returns -1),
  // so a watchdog has to be armed first. Dart then stops the streaming JVM and
  // posts WM_QUIT; if that never happens the window is destroyed (and the app
  // exits) from here instead of leaving an unclosable window behind.
  constexpr UINT_PTR kCloseWatchdogId = 0x4B4Eu;  // 'KN'
  constexpr UINT kCloseWatchdogMs = 5000;
  if (message == WM_CLOSE) {
    if (close_watchdog_ == 0) {
      close_watchdog_ = ::SetTimer(hwnd, kCloseWatchdogId, kCloseWatchdogMs, nullptr);
    }
  } else if (message == WM_TIMER && wparam == kCloseWatchdogId) {
    close_watchdog_ = 0;
    ::KillTimer(hwnd, kCloseWatchdogId);
    ::DestroyWindow(hwnd);
    return 0;
  } else if (message == kTrayCallbackMessage) {
    // Balloon click: a single outstanding notification routes by id; when two
    // or more were shown, ask Dart for the chooser instead of guessing the
    // episode. Ordinary tray clicks (WM_LBUTTONUP) do not open a reminder.
    if (lparam == NIN_BALLOONUSERCLICK && notification_channel_ &&
        !notification_ids_.empty()) {
      const std::string payload = notification_ids_.size() == 1
                                      ? notification_ids_.front()
                                      : "__multiple__";
      notification_ids_.clear();
      notification_channel_->InvokeMethod(
          "clicked",
          std::make_unique<flutter::EncodableValue>(payload));
    }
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
