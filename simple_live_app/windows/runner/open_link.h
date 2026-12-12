#ifndef RUNNER_OPEN_LINK_H_
#define RUNNER_OPEN_LINK_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <memory>
#include <string>
#include <vector>

// Opening a live room from outside the app; the Dart side is
// lib/services/open_link_service.dart.
//
// The URL scheme (OpenLink.scheme in Dart, kScheme in open_link.cpp) is
// registered for the current user when the main window process starts. A
// second process started with a link hands it to the running main window in
// Dart (lib/app/link_forward.dart) and quits. Text and links dropped on the
// main window go to Dart over the method channel simple_live/open_link as
// open(text).

// True for the arguments of a multi-window secondary process (--sl-secondary,
// see SecondaryLaunch in Dart). Those processes neither register the scheme
// nor take links.
bool IsSecondaryWindowLaunch(const std::vector<std::string>& arguments);

// Points HKCU\Software\Classes\<scheme> at this exe ("<exe>" "%1"). Writes only
// when the entry is missing or names another command. Skipped for MSIX
// installs, whose registry writes stay inside the package.
void RegisterLinkProtocol();

// An OLE drop target on the Flutter view that accepts text and links
// (CF_UNICODETEXT, UniformResourceLocatorW). Needs OleInitialize on this
// thread. Revokes itself when destroyed; destroy it before the view and the
// engine go away.
class LinkDropTarget {
 public:
  LinkDropTarget(flutter::BinaryMessenger* messenger, HWND view);
  ~LinkDropTarget();
  LinkDropTarget(const LinkDropTarget&) = delete;
  LinkDropTarget& operator=(const LinkDropTarget&) = delete;

 private:
  class Target;

  void Send(const std::wstring& text);

  HWND view_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  // Reference counted (COM); null when registration failed.
  Target* target_ = nullptr;
};

#endif  // RUNNER_OPEN_LINK_H_
