import Cocoa
import FlutterMacOS

@NSApplicationMain
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }
}

/// 从外部打开直播间（通道 simple_live/open_link，Dart 端是 lib/services/open_link_service.dart）。
/// 本 App 的链接交给 Dart（open）；Dart 就绪前收到的先存着，Dart 调用 ready 时取走
final class OpenLinkChannel: NSObject, FlutterAppLifecycleDelegate {
  static let shared = OpenLinkChannel()

  /// 本 App 的 URL Scheme，和 Dart 的 OpenLink.scheme、Info.plist 一致
  static let scheme = "simpleliven"

  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pending: [String] = []

  func attach(registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "simple_live/open_link", binaryMessenger: registrar.messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self, call.method == "ready" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.ready = true
      result(self.pending)
      self.pending.removeAll()
    }
    self.channel = channel
    registrar.addApplicationDelegate(self)
  }

  /// 系统交来的链接（FlutterAppDelegate 的 application(_:open:) 转来）。
  /// 协议里的 handleOpenURLs: 在 Swift 中的名字是 handleOpen(_:)
  @objc(handleOpenURLs:)
  func handleOpen(_ urls: [URL]) -> Bool {
    var handled = false
    for url in urls where url.scheme?.lowercased() == OpenLinkChannel.scheme {
      receive(url.absoluteString)
      handled = true
    }
    return handled
  }

  private func receive(_ text: String) {
    if ready, let channel = channel {
      channel.invokeMethod("open", arguments: text)
      return
    }
    pending.append(text)
    if pending.count > 3 {
      pending.removeFirst(pending.count - 3)
    }
  }
}
