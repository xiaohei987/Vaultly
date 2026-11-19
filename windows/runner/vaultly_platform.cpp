#include "vaultly_platform.h"

#include <windows.h>
#include <dpapi.h>
#include <shlobj.h>
#include <shobjidl_core.h>

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <future>
#include <memory>
#include <string>
#include <thread>
#include <vector>

// Windows Hello（C++/WinRT，ADR 0013 约束二）。
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Credentials.UI.h>

namespace vaultly {
namespace {

using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr char kChannelName[] = "vaultly/platform";
constexpr wchar_t kAppDirName[] = L"Vaultly";

// 安全存储文件格式（interfaces/0002 桌面列留档）：
// 4 字节魔数 "VLYS" + 1 字节版本 + DPAPI（CryptProtectData，当前用户作用域）
// 包裹的密文。密文落应用数据目录 secure 子目录，文件名由键名净化而来。
constexpr uint8_t kSecureMagic[] = {'V', 'L', 'Y', 'S'};
constexpr uint8_t kSecureVersion = 1;

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return {};
  }
  const int size = ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(),
                                         static_cast<int>(wide.size()), nullptr,
                                         0, nullptr, nullptr);
  std::string out(static_cast<size_t>(size), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()),
                        out.data(), size, nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return {};
  }
  const int size = ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(),
                                         static_cast<int>(utf8.size()), nullptr, 0);
  std::wstring out(static_cast<size_t>(size), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()),
                        out.data(), size);
  return out;
}

constexpr char kBase64Chars[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

std::string Base64Encode(const uint8_t* data, size_t length) {
  std::string out;
  out.reserve(((length + 2) / 3) * 4);
  size_t i = 0;
  while (i + 3 <= length) {
    const uint32_t n = (data[i] << 16) | (data[i + 1] << 8) | data[i + 2];
    out += kBase64Chars[(n >> 18) & 0x3f];
    out += kBase64Chars[(n >> 12) & 0x3f];
    out += kBase64Chars[(n >> 6) & 0x3f];
    out += kBase64Chars[n & 0x3f];
    i += 3;
  }
  const size_t rest = length - i;
  if (rest == 1) {
    const uint32_t n = data[i] << 16;
    out += kBase64Chars[(n >> 18) & 0x3f];
    out += kBase64Chars[(n >> 12) & 0x3f];
    out += "==";
  } else if (rest == 2) {
    const uint32_t n = (data[i] << 16) | (data[i + 1] << 8);
    out += kBase64Chars[(n >> 18) & 0x3f];
    out += kBase64Chars[(n >> 12) & 0x3f];
    out += kBase64Chars[(n >> 6) & 0x3f];
    out += "=";
  }
  return out;
}

std::vector<uint8_t> Base64Decode(const std::string& input) {
  auto value_of = [](char c) -> int {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
  };
  std::vector<uint8_t> out;
  uint32_t buffer = 0;
  int bits = 0;
  for (const char c : input) {
    if (c == '=' || c == '\n' || c == '\r') {
      continue;
    }
    const int v = value_of(c);
    if (v < 0) {
      return {};
    }
    buffer = (buffer << 6) | static_cast<uint32_t>(v);
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out.push_back(static_cast<uint8_t>((buffer >> bits) & 0xff));
    }
  }
  return out;
}

// 应用数据目录（%APPDATA%\Vaultly；不存在时创建，features/0008）。
std::wstring AppDataDir() {
  PWSTR roaming = nullptr;
  if (FAILED(::SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr,
                                    &roaming))) {
    return {};
  }
  std::wstring dir = std::wstring(roaming) + L"\\" + kAppDirName;
  ::CoTaskMemFree(roaming);
  ::CreateDirectoryW(dir.c_str(), nullptr);
  return dir;
}

// 键名 → 安全存储文件路径。键名为 ASCII（Dart 侧约定），非安全字符
// 统一替换为下划线，杜绝路径穿越。
std::wstring SecureStorePath(const std::string& key) {
  std::wstring dir = AppDataDir() + L"\\secure";
  ::CreateDirectoryW(dir.c_str(), nullptr);
  std::wstring name;
  for (const char c : key) {
    const bool safe = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                      (c >= '0' && c <= '9') || c == '.' || c == '-' || c == '_';
    name += safe ? static_cast<wchar_t>(c) : L'_';
  }
  return dir + L"\\" + name + L".bin";
}

bool WriteFileAtomic(const std::wstring& path,
                     const std::vector<uint8_t>& bytes) {
  const std::wstring tmp = path + L".tmp";
  HANDLE file = ::CreateFileW(tmp.c_str(), GENERIC_WRITE, 0, nullptr,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return false;
  }
  DWORD written = 0;
  const BOOL ok =
      ::WriteFile(file, bytes.data(), static_cast<DWORD>(bytes.size()),
                  &written, nullptr);
  ::CloseHandle(file);
  if (!ok || written != bytes.size()) {
    ::DeleteFileW(tmp.c_str());
    return false;
  }
  return ::MoveFileExW(tmp.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING) != 0;
}

std::vector<uint8_t> ReadFileBytes(const std::wstring& path) {
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ,
                              nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL,
                              nullptr);
  if (file == INVALID_HANDLE_VALUE) {
    return {};
  }
  LARGE_INTEGER size{};
  if (!::GetFileSizeEx(file, &size) || size.QuadPart <= 0 ||
      size.QuadPart > 64 * 1024 * 1024) {
    ::CloseHandle(file);
    return {};
  }
  std::vector<uint8_t> out(static_cast<size_t>(size.QuadPart));
  DWORD read = 0;
  const BOOL ok = ::ReadFile(file, out.data(), static_cast<DWORD>(out.size()),
                             &read, nullptr);
  ::CloseHandle(file);
  if (!ok) {
    return {};
  }
  out.resize(read);
  return out;
}

// DPAPI 按当前用户作用域包裹（ADR 0013：与 Android「Keystore 包裹 +
// 密文落普通文件」形态对等）。失败返回空向量。
std::vector<uint8_t> DpapiProtect(const std::vector<uint8_t>& plain) {
  DATA_BLOB in{};
  in.pbData = const_cast<BYTE*>(plain.data());
  in.cbData = static_cast<DWORD>(plain.size());
  DATA_BLOB out{};
  if (!::CryptProtectData(&in, L"vaultly", nullptr, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    return {};
  }
  std::vector<uint8_t> result(out.pbData, out.pbData + out.cbData);
  ::LocalFree(out.pbData);
  return result;
}

std::vector<uint8_t> DpapiUnprotect(const std::vector<uint8_t>& blob) {
  DATA_BLOB in{};
  in.pbData = const_cast<BYTE*>(blob.data());
  in.cbData = static_cast<DWORD>(blob.size());
  DATA_BLOB out{};
  if (!::CryptUnprotectData(&in, nullptr, nullptr, nullptr, nullptr,
                            CRYPTPROTECT_UI_FORBIDDEN, &out)) {
    return {};
  }
  std::vector<uint8_t> result(out.pbData, out.pbData + out.cbData);
  ::LocalFree(out.pbData);
  return result;
}

std::string GetStringArg(const EncodableMap* args, const char* name) {
  if (args == nullptr) {
    return {};
  }
  const auto it = args->find(EncodableValue(name));
  if (it == args->end()) {
    return {};
  }
  const auto* s = std::get_if<std::string>(&it->second);
  return s != nullptr ? *s : std::string();
}

// Windows Hello 认证 / 可用性检测。WinRT 调用在后台 MTA 线程执行
// （平台线程为 STA，阻塞其上存在消息泵风险），结果经 future 回传。
// 任何异常吞掉返回 false（语义与移动端一致：失败 / 不可用即 false）。
template <typename Fn>
bool HelloCall(Fn&& fn) {
  std::promise<bool> promise;
  auto future = promise.get_future();
  std::thread(
      [promise = std::move(promise), fn = std::forward<Fn>(fn)]() mutable {
    bool ok = false;
    try {
      winrt::init_apartment(winrt::apartment_type::multi_threaded);
      ok = fn();
    } catch (...) {
      // Windows Hello 不可用 / 用户取消 / 系统异常一律按未通过处理。
      ok = false;
    }
    try {
      promise.set_value(ok);
    } catch (...) {
    }
  }).detach();
  return future.get();
}

bool HelloAuthenticate(const std::string& reason) {
  return HelloCall([reason]() {
    const auto availability =
        winrt::Windows::Security::Credentials::UI::UserConsentVerifier::
            CheckAvailabilityAsync()
                .get();
    if (availability !=
        winrt::Windows::Security::Credentials::UI::
            UserConsentVerifierAvailability::Available) {
      return false;
    }
    const auto consent =
        winrt::Windows::Security::Credentials::UI::UserConsentVerifier::
            RequestVerificationAsync(winrt::to_hstring(reason))
                .get();
    return consent == winrt::Windows::Security::Credentials::UI::
                          UserConsentVerificationResult::Verified;
  });
}

bool HelloAvailable() {
  return HelloCall([]() {
    const auto availability =
        winrt::Windows::Security::Credentials::UI::UserConsentVerifier::
            CheckAvailabilityAsync()
                .get();
    return availability == winrt::Windows::Security::Credentials::UI::
                               UserConsentVerifierAvailability::Available;
  });
}

// 扩展名列表 → 通用过滤器模式（"*.a;*.b"），无扩展名时不过滤。
std::wstring BuildPattern(const std::vector<std::string>& extensions) {
  std::wstring pattern;
  for (const auto& ext : extensions) {
    if (ext.empty() || ext == "*") {
      return {};
    }
    std::wstring e = Utf8ToWide(ext);
    if (!e.empty() && e.front() != L'.') {
      e.insert(e.begin(), L'.');
    }
    if (!pattern.empty()) {
      pattern += L";";
    }
    pattern += L"*" + e;
  }
  return pattern;
}

// 系统对话框取消（ERROR_CANCELLED 封装为 HRESULT 0x800704C7）。
constexpr HRESULT kDialogCancelled = HRESULT_FROM_WIN32(ERROR_CANCELLED);

// 系统「打开文件」对话框：返回 {name, data(base64)}；取消返回 null。
void HandlePickFile(const EncodableMap* args,
                    std::unique_ptr<flutter::MethodResult<EncodableValue>>
                        result) {
  std::vector<std::string> extensions;
  if (args != nullptr) {
    const auto it = args->find(EncodableValue("extensions"));
    if (it != args->end()) {
      if (const auto* list = std::get_if<std::vector<EncodableValue>>(&it->second)) {
        for (const auto& item : *list) {
          if (const auto* s = std::get_if<std::string>(&item)) {
            extensions.push_back(*s);
          }
        }
      }
    }
  }

  IFileOpenDialog* dialog = nullptr;
  HRESULT hr = ::CoCreateInstance(CLSID_FileOpenDialog, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr)) {
    result->Error("pick_failed", "无法创建文件对话框");
    return;
  }
  std::vector<uint8_t> bytes;
  std::string file_name;
  std::wstring pattern = BuildPattern(extensions);
  std::wstring label = L"支持的文件";
  std::wstring any_label = L"所有文件";
  std::wstring any_pattern = L"*.*";
  bool succeeded = false;
  do {
    DWORD options = 0;
    if (FAILED(dialog->GetOptions(&options))) {
      break;
    }
    if (FAILED(dialog->SetOptions(options | FOS_FORCEFILESYSTEM |
                                  FOS_PATHMUSTEXIST | FOS_FILEMUSTEXIST))) {
      break;
    }
    if (!pattern.empty()) {
      const COMDLG_FILTERSPEC specs[] = {
          {label.c_str(), pattern.c_str()},
          {any_label.c_str(), any_pattern.c_str()},
      };
      dialog->SetFileTypes(2, specs);
      dialog->SetFileTypeIndex(1);
    }
    const HRESULT show = dialog->Show(::GetActiveWindow());
    if (show == kDialogCancelled) {
      // 用户取消：与移动端语义对齐，返回 null。注意 Success 的参数为
      // const EncodableValue&，传 nullptr 会经隐式 bool 构造发出 false
      // 而非 null，必须用默认构造（monostate）表达 null。
      dialog->Release();
      result->Success(EncodableValue());
      return;
    }
    if (FAILED(show)) {
      break;
    }
    IShellItem* item = nullptr;
    if (FAILED(dialog->GetResult(&item))) {
      break;
    }
    PWSTR path = nullptr;
    if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
      std::wstring wide_path(path);
      ::CoTaskMemFree(path);
      bytes = ReadFileBytes(wide_path);
      const size_t slash = wide_path.find_last_of(L"\\/");
      file_name = WideToUtf8(slash == std::wstring::npos
                                 ? wide_path
                                 : wide_path.substr(slash + 1));
      succeeded = true;
    }
    item->Release();
  } while (false);
  dialog->Release();
  if (!succeeded) {
    result->Error("pick_failed", "读取所选文件失败");
    return;
  }
  EncodableMap out;
  out[EncodableValue("name")] = EncodableValue(file_name);
  out[EncodableValue("data")] =
      EncodableValue(Base64Encode(bytes.data(), bytes.size()));
  result->Success(EncodableValue(out));
}

// 系统「另存为」对话框写盘：返回 bool；失败 / 取消统一 false
// （桌面恒可用指对话框可用性，取消仍为 false，语义与移动端一致）。
void HandleSaveFile(const EncodableMap* args,
                    std::unique_ptr<flutter::MethodResult<EncodableValue>>
                        result) {
  const std::string file_name = GetStringArg(args, "fileName");
  const std::string data_b64 = GetStringArg(args, "data");
  const std::vector<uint8_t> bytes = Base64Decode(data_b64);

  IFileSaveDialog* dialog = nullptr;
  HRESULT hr = ::CoCreateInstance(CLSID_FileSaveDialog, nullptr,
                                  CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
  if (FAILED(hr)) {
    result->Success(EncodableValue(false));
    return;
  }
  bool succeeded = false;
  std::wstring suggested = Utf8ToWide(file_name);
  if (suggested.empty()) {
    suggested = L"untitled";
  }
  do {
    DWORD options = 0;
    if (FAILED(dialog->GetOptions(&options))) {
      break;
    }
    if (FAILED(dialog->SetOptions(options | FOS_OVERWRITEPROMPT |
                                  FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST))) {
      break;
    }
    if (FAILED(dialog->SetFileName(suggested.c_str()))) {
      break;
    }
    // 默认扩展名取建议文件名后缀。
    const size_t dot = suggested.find_last_of(L'.');
    if (dot != std::wstring::npos && dot + 1 < suggested.size()) {
      dialog->SetDefaultExtension(suggested.substr(dot + 1).c_str());
    }
    const HRESULT show = dialog->Show(::GetActiveWindow());
    if (show == kDialogCancelled) {
      dialog->Release();
      result->Success(EncodableValue(false));
      return;
    }
    if (FAILED(show)) {
      break;
    }
    IShellItem* item = nullptr;
    if (FAILED(dialog->GetResult(&item))) {
      break;
    }
    PWSTR path = nullptr;
    if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) {
      const std::wstring wide_path(path);
      ::CoTaskMemFree(path);
      succeeded = WriteFileAtomic(wide_path, bytes);
    }
    item->Release();
  } while (false);
  dialog->Release();
  result->Success(EncodableValue(succeeded));
}

// 通道分发。未实现的方法（shareFile / scanQrCode / openAppSettings）
// 走 NotImplemented → Dart 侧 MissingPluginException（interfaces/0002 约定）。
void HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
  const std::string& method = call.method_name();
  const auto* args = std::get_if<EncodableMap>(call.arguments());

  if (method == "getAppDataDir") {
    const std::wstring dir = AppDataDir();
    if (dir.empty()) {
      result->Error("no_dir", "无法获取应用数据目录");
      return;
    }
    result->Success(EncodableValue(WideToUtf8(dir)));
    return;
  }
  if (method == "secureWrite") {
    const std::string key = GetStringArg(args, "key");
    const std::vector<uint8_t> bytes =
        Base64Decode(GetStringArg(args, "value"));
    const std::vector<uint8_t> blob = DpapiProtect(bytes);
    std::vector<uint8_t> file;
    file.insert(file.end(), std::begin(kSecureMagic), std::end(kSecureMagic));
    file.push_back(kSecureVersion);
    file.insert(file.end(), blob.begin(), blob.end());
    if (key.empty() || blob.empty() ||
        !WriteFileAtomic(SecureStorePath(key), file)) {
      result->Error("secure_store_failed", "安全存储写入失败");
      return;
    }
    result->Success();
    return;
  }
  if (method == "secureRead") {
    const std::string key = GetStringArg(args, "key");
    const std::vector<uint8_t> file = ReadFileBytes(SecureStorePath(key));
    // 文件缺失 / 格式不符 → null（与移动端「无记录」语义对齐）。
    if (key.empty() || file.size() < sizeof(kSecureMagic) + 1 ||
        std::memcmp(file.data(), kSecureMagic, sizeof(kSecureMagic)) != 0 ||
        file[sizeof(kSecureMagic)] != kSecureVersion) {
      result->Success(EncodableValue());
      return;
    }
    const std::vector<uint8_t> plain = DpapiUnprotect(
        std::vector<uint8_t>(file.begin() + sizeof(kSecureMagic) + 1,
                             file.end()));
    if (plain.empty()) {
      // DPAPI 解包失败（换用户 / 数据损坏）：按不存在处理，调用方回落主密码。
      result->Success(EncodableValue());
      return;
    }
    result->Success(
        EncodableValue(Base64Encode(plain.data(), plain.size())));
    return;
  }
  if (method == "secureDelete") {
    const std::string key = GetStringArg(args, "key");
    if (!key.empty()) {
      ::DeleteFileW(SecureStorePath(key).c_str());
    }
    result->Success();
    return;
  }
  if (method == "authenticate") {
    result->Success(EncodableValue(HelloAuthenticate(GetStringArg(args, "reason"))));
    return;
  }
  if (method == "isBiometricAvailable") {
    result->Success(EncodableValue(HelloAvailable()));
    return;
  }
  if (method == "pickFile") {
    HandlePickFile(args, std::move(result));
    return;
  }
  if (method == "saveFile") {
    HandleSaveFile(args, std::move(result));
    return;
  }
  result->NotImplemented();
}

}  // namespace

void RegisterVaultlyPlatform(flutter::FlutterEngine* engine) {
  // handler 持有通道 shared_ptr，保证通道生命周期覆盖全部回调。
  auto channel = std::make_shared<
      flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), kChannelName,
      &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [channel](const flutter::MethodCall<EncodableValue>& call,
                std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        HandleMethodCall(call, std::move(result));
      });
}

}  // namespace vaultly
