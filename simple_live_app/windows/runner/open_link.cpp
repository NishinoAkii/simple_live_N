#include "open_link.h"

#include <appmodel.h>
#include <flutter/standard_method_codec.h>
#include <ole2.h>

#include <algorithm>
#include <optional>

#include "utils.h"

namespace {

// The app's URL scheme. Keep it the same as OpenLink.scheme in
// lib/app/open_link.dart and the Android, iOS and macOS manifests.
constexpr wchar_t kScheme[] = L"simpleliven";
constexpr char kChannel[] = "simple_live/open_link";
// Longer drops are cut, as Dart does (OpenLink.maxText).
constexpr size_t kMaxChars = 8192;

std::optional<std::wstring> ReadUserString(const std::wstring& key,
                                           const wchar_t* name) {
  DWORD bytes = 0;
  if (::RegGetValueW(HKEY_CURRENT_USER, key.c_str(), name, RRF_RT_REG_SZ,
                     nullptr, nullptr, &bytes) != ERROR_SUCCESS) {
    return std::nullopt;
  }
  std::wstring value(bytes / sizeof(wchar_t) + 1, L'\0');
  bytes = static_cast<DWORD>(value.size() * sizeof(wchar_t));
  if (::RegGetValueW(HKEY_CURRENT_USER, key.c_str(), name, RRF_RT_REG_SZ,
                     nullptr, value.data(), &bytes) != ERROR_SUCCESS) {
    return std::nullopt;
  }
  value.resize(::wcsnlen(value.c_str(), value.size()));
  return value;
}

bool WriteUserString(const std::wstring& key, const wchar_t* name,
                     const std::wstring& value) {
  HKEY handle = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, key.c_str(), 0, nullptr,
                        REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, nullptr,
                        &handle, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  const LSTATUS status = ::RegSetValueExW(
      handle, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()),
      static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
  ::RegCloseKey(handle);
  return status == ERROR_SUCCESS;
}

std::wstring ExePath() {
  std::wstring path(MAX_PATH, L'\0');
  while (path.size() <= 32768) {
    const DWORD length = ::GetModuleFileNameW(
        nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (length == 0) {
      return L"";
    }
    if (length < path.size()) {
      path.resize(length);
      return path;
    }
    path.resize(path.size() * 2);
  }
  return L"";
}

bool IsPackaged() {
  // Looked up at run time: Windows 7 (the Win7 package) has no such
  // function and no packaged apps.
  using GetPackageName = LONG(WINAPI*)(UINT32*, PWSTR);
  const HMODULE kernel = ::GetModuleHandleW(L"kernel32.dll");
  if (kernel == nullptr) {
    return false;
  }
  const auto get_name = reinterpret_cast<GetPackageName>(
      ::GetProcAddress(kernel, "GetCurrentPackageFullName"));
  if (get_name == nullptr) {
    return false;
  }
  UINT32 length = 0;
  return get_name(&length, nullptr) != APPMODEL_ERROR_NO_PACKAGE;
}

CLIPFORMAT UrlFormat() {
  static const CLIPFORMAT format = static_cast<CLIPFORMAT>(
      ::RegisterClipboardFormatW(L"UniformResourceLocatorW"));
  return format;
}

bool HasFormat(IDataObject* data, CLIPFORMAT format) {
  FORMATETC request = {format, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  return format != 0 && data->QueryGetData(&request) == S_OK;
}

// The UTF-16 text of one format, empty when the data has none.
std::wstring ReadFormat(IDataObject* data, CLIPFORMAT format) {
  if (format == 0) {
    return L"";
  }
  FORMATETC request = {format, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
  STGMEDIUM medium = {};
  if (FAILED(data->GetData(&request, &medium))) {
    return L"";
  }
  std::wstring text;
  if (medium.tymed == TYMED_HGLOBAL && medium.hGlobal != nullptr) {
    const size_t chars = std::min<size_t>(
        ::GlobalSize(medium.hGlobal) / sizeof(wchar_t), kMaxChars);
    const auto* locked =
        static_cast<const wchar_t*>(::GlobalLock(medium.hGlobal));
    if (locked != nullptr) {
      text.assign(locked, ::wcsnlen(locked, chars));
      ::GlobalUnlock(medium.hGlobal);
    }
  }
  ::ReleaseStgMedium(&medium);
  return text;
}

}  // namespace

bool IsSecondaryWindowLaunch(const std::vector<std::string>& arguments) {
  return std::find(arguments.begin(), arguments.end(), "--sl-secondary") !=
         arguments.end();
}

void RegisterLinkProtocol() {
  if (IsPackaged()) {
    return;
  }
  const std::wstring exe = ExePath();
  if (exe.empty()) {
    return;
  }
  const std::wstring command = L"\"" + exe + L"\" \"%1\"";
  const std::wstring key = std::wstring(L"Software\\Classes\\") + kScheme;
  const std::wstring command_key = key + L"\\shell\\open\\command";
  if (ReadUserString(command_key, nullptr) == command &&
      ReadUserString(key, L"URL Protocol").has_value()) {
    return;
  }
  WriteUserString(key, nullptr, L"URL:Simple Live N");
  WriteUserString(key, L"URL Protocol", L"");
  WriteUserString(command_key, nullptr, command);
}

// The COM object registered with RegisterDragDrop. OLE holds references to it
// while a drag is over the window; the owner detaches before it goes away.
class LinkDropTarget::Target : public IDropTarget {
 public:
  explicit Target(LinkDropTarget* owner) : owner_(owner) {}

  void Detach() { owner_ = nullptr; }

  // IUnknown
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid,
                                           void** object) override {
    if (object == nullptr) {
      return E_POINTER;
    }
    if (riid == IID_IUnknown || riid == IID_IDropTarget) {
      *object = static_cast<IDropTarget*>(this);
      AddRef();
      return S_OK;
    }
    *object = nullptr;
    return E_NOINTERFACE;
  }

  ULONG STDMETHODCALLTYPE AddRef() override {
    return static_cast<ULONG>(::InterlockedIncrement(&references_));
  }

  ULONG STDMETHODCALLTYPE Release() override {
    const LONG left = ::InterlockedDecrement(&references_);
    if (left == 0) {
      delete this;
    }
    return static_cast<ULONG>(left);
  }

  // IDropTarget. |effect| comes in as the effects the source allows.
  HRESULT STDMETHODCALLTYPE DragEnter(IDataObject* data,
                                      DWORD key_state,
                                      POINTL point,
                                      DWORD* effect) override {
    accepted_ = owner_ != nullptr && data != nullptr &&
                (HasFormat(data, UrlFormat()) ||
                 HasFormat(data, CF_UNICODETEXT));
    return Answer(effect);
  }

  HRESULT STDMETHODCALLTYPE DragOver(DWORD key_state,
                                     POINTL point,
                                     DWORD* effect) override {
    return Answer(effect);
  }

  HRESULT STDMETHODCALLTYPE DragLeave() override {
    accepted_ = false;
    return S_OK;
  }

  HRESULT STDMETHODCALLTYPE Drop(IDataObject* data,
                                 DWORD key_state,
                                 POINTL point,
                                 DWORD* effect) override {
    const HRESULT answer = Answer(effect);
    const bool accepted = accepted_ && SUCCEEDED(answer) &&
                          *effect != DROPEFFECT_NONE && data != nullptr;
    accepted_ = false;
    if (!accepted) {
      return answer;
    }
    // A dragged link carries its address as a URL; plain text otherwise.
    std::wstring text = ReadFormat(data, UrlFormat());
    if (text.empty()) {
      text = ReadFormat(data, CF_UNICODETEXT);
    }
    if (!text.empty() && owner_ != nullptr) {
      owner_->Send(text);
    }
    return S_OK;
  }

 private:
  ~Target() = default;

  // Copy when the source allows it, so a dragged selection is never moved
  // out of its editor; a link otherwise.
  HRESULT Answer(DWORD* effect) const {
    if (effect == nullptr) {
      return E_INVALIDARG;
    }
    if (!accepted_) {
      *effect = DROPEFFECT_NONE;
    } else if (*effect & DROPEFFECT_COPY) {
      *effect = DROPEFFECT_COPY;
    } else if (*effect & DROPEFFECT_LINK) {
      *effect = DROPEFFECT_LINK;
    } else {
      *effect = DROPEFFECT_NONE;
    }
    return S_OK;
  }

  LONG references_ = 1;
  bool accepted_ = false;
  LinkDropTarget* owner_;
};

LinkDropTarget::LinkDropTarget(flutter::BinaryMessenger* messenger, HWND view)
    : view_(view) {
  channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, kChannel, &flutter::StandardMethodCodec::GetInstance());
  target_ = new Target(this);
  if (view_ == nullptr || FAILED(::RegisterDragDrop(view_, target_))) {
    target_->Detach();
    target_->Release();
    target_ = nullptr;
  }
}

LinkDropTarget::~LinkDropTarget() {
  if (target_ != nullptr) {
    target_->Detach();
    ::RevokeDragDrop(view_);
    target_->Release();
    target_ = nullptr;
  }
  channel_.reset();
}

void LinkDropTarget::Send(const std::wstring& text) {
  if (!channel_) {
    return;
  }
  const std::string utf8 = Utf8FromUtf16(text.c_str());
  if (utf8.empty()) {
    return;
  }
  channel_->InvokeMethod("open",
                         std::make_unique<flutter::EncodableValue>(utf8));
}
