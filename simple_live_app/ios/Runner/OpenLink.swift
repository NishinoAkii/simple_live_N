import AppIntents
import Flutter
import UIKit

/// 从外部打开直播间（通道 simple_live/open_link，Dart 端是 lib/services/open_link_service.dart）。
/// 原生 -> Dart：open(text)；Dart -> 原生：ready，返回 Dart 就绪前收到的文字并开始直接转交。
/// 收本 App 的链接（场景的 openURLContexts，App 没在运行时是 willConnectTo）
/// 和快捷指令交来的文字（OpenLinkIntent）
final class OpenLinkBridge: NSObject, FlutterSceneLifeCycleDelegate {
  static let shared = OpenLinkBridge()

  /// 本 App 的 URL Scheme，和 Dart 的 OpenLink.scheme、Info.plist 一致
  static let scheme = "simpleliven"

  private var channel: FlutterMethodChannel?
  private var ready = false
  private var pending: [String] = []

  func attach(registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "simple_live/open_link", binaryMessenger: registrar.messenger())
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
    registrar.addSceneDelegate(self)
  }

  /// 交给 Dart，Dart 还没准备好时先存着
  func receive(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty {
      return
    }
    if ready, let channel = channel {
      channel.invokeMethod("open", arguments: text)
      return
    }
    pending.append(text)
    if pending.count > 3 {
      pending.removeFirst(pending.count - 3)
    }
  }

  /// 本 App 的链接交给 Dart；有本 App 的链接时返回 true（Flutter 不再当作路由处理）
  private func receive(urls: [URL]) -> Bool {
    var handled = false
    for url in urls where url.scheme?.lowercased() == OpenLinkBridge.scheme {
      receive(url.absoluteString)
      handled = true
    }
    return handled
  }

  // App 没在运行时点了链接
  @objc(scene:willConnectToSession:options:)
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let contexts = connectionOptions?.urlContexts else {
      return false
    }
    return receive(urls: contexts.map { $0.url })
  }

  // App 开着时点了链接
  @objc(scene:openURLContexts:)
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    return receive(urls: URLContexts.map { $0.url })
  }
}

/// 快捷指令的动作“在 Simple Live N 中打开链接”：交来链接或分享文字，打开 App 后进直播间
@available(iOS 16.0, *)
struct OpenLinkIntent: AppIntent {
  static var title: LocalizedStringResource = "在 Simple Live N 中打开链接"
  static var description = IntentDescription("打开链接或分享文字里的直播间")
  static var openAppWhenRun: Bool = true

  @Parameter(title: "链接或分享文字")
  var text: String

  static var parameterSummary: some ParameterSummary {
    Summary("在 Simple Live N 中打开 \(\.$text)")
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    OpenLinkBridge.shared.receive(text)
    return .result()
  }
}

/// 不用另建快捷指令即可使用的动作（Siri、聚焦搜索）
@available(iOS 16.0, *)
struct OpenLinkShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: OpenLinkIntent(),
      phrases: [
        "在 \(.applicationName) 中打开链接",
        "用 \(.applicationName) 打开链接",
      ]
    )
  }
}
