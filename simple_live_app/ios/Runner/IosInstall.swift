// 更新：判断本 App 由谁安装，把安装包交给用户。通道 simple_live/ios_install（ios_install_host.dart）。
// detect：安装来源（liveContainer / trollStore / sideStore / altStore / unknown）和 LiveContainer 的信息。
// exportFile：存储到“文件”（用户选位置），返回是否存好。
// openIn：用其他应用打开，没有能打开的应用时返回 false。
// excludeFromBackup：不进 iCloud 备份。
// 只在主线程使用
import Flutter
import ObjectiveC
import UIKit

enum IosInstall {
  /// 导出界面和“用其他应用打开”菜单显示期间要留着引用，否则会被释放
  private static var exportDelegate: IosInstallExportDelegate?
  private static var interaction: UIDocumentInteractionController?

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "simple_live/ios_install", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let path = (call.arguments as? [String: Any])?["path"] as? String ?? ""
      switch call.method {
      case "detect":
        result(IosInstall.detect())
      case "exportFile":
        IosInstall.exportFile(path, result: result)
      case "openIn":
        result(IosInstall.openIn(path))
      case "excludeFromBackup":
        result(IosInstall.excludeFromBackup(path))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func detect() -> [String: Any] {
    let fm = FileManager.default
    let env = ProcessInfo.processInfo.environment
    let bundleURL = Bundle.main.bundleURL
    let info = Bundle.main.infoDictionary ?? [:]
    var r: [String: Any] = ["bundleId": Bundle.main.bundleIdentifier ?? ""]
    if let id = info["ALTBundleIdentifier"] as? String {
      r["altBundleId"] = id
    }

    // 1. LiveContainer 先查：它换掉了 Bundle.main，别的标记不可信
    let lcHome = env["LC_HOME_PATH"]
    if lcHome != nil
      || NSClassFromString("LCSharedUtils") != nil
      || fm.fileExists(atPath: bundleURL.appendingPathComponent("LCAppInfo.plist").path)
      || info["LCDataUUID"] != nil
    {
      r["source"] = "liveContainer"
      r["lcHome"] = lcHome ?? ""
      r["lcScheme"] = lcString("lcAppUrlScheme") ?? "livecontainer"
      r["lcLiveProcess"] = env["LP_HOME_PATH"] != nil || lcBool("isLiveProcess")
      r["lcShared"] = lcBool("isSharedApp")
      return r
    }
    // 2. TrollStore：标记在 .app 的上一级（bundle 容器）
    let container = bundleURL.deletingLastPathComponent()
    if access(container.appendingPathComponent("_TrollStore").path, F_OK) == 0 {
      r["source"] = "trollStore"
      return r
    }
    if access(container.appendingPathComponent("_TrollStoreLite").path, F_OK) == 0 {
      r["source"] = "trollStore"
      r["trollStoreLite"] = true
      return r
    }
    // 3. SideStore 0.6+ / AltStore（含 SideStore 0.5.x）：重签时加的 URL scheme 和 UTI
    let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? [])
      .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
    let utis = (info["UTExportedTypeDeclarations"] as? [[String: Any]] ?? [])
      .compactMap { $0["UTTypeIdentifier"] as? String }
    if schemes.contains(where: { $0.hasPrefix("sidestore-") })
      || utis.contains(where: { $0.hasPrefix("io.sidestore.Installed.") })
    {
      r["source"] = "sideStore"
      return r
    }
    if schemes.contains(where: { $0.hasPrefix("altstore-") })
      || utis.contains(where: { $0.hasPrefix("io.altstore.Installed.") })
      || r["altBundleId"] != nil
    {
      r["source"] = "altStore"
      return r
    }
    r["source"] = "unknown"
    r["hasProvision"] = fm.fileExists(
      atPath: bundleURL.appendingPathComponent("embedded.mobileprovision").path)
    return r
  }

  /// LiveContainer 的非公开类方法（NSUserDefaults(LiveContainer)），没有时返回 nil / false
  private static func lcString(_ name: String) -> String? {
    let sel = NSSelectorFromString(name)
    guard class_getClassMethod(UserDefaults.self, sel) != nil else { return nil }
    return (UserDefaults.self as AnyObject).perform(sel)?.takeUnretainedValue() as? String
  }

  private static func lcBool(_ name: String) -> Bool {
    let sel = NSSelectorFromString(name)
    guard let method = class_getClassMethod(UserDefaults.self, sel) else { return false }
    typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
    let getter = unsafeBitCast(method_getImplementation(method), to: Getter.self)
    return getter(UserDefaults.self as AnyObject, sel)
  }

  private static func exportFile(_ path: String, result: @escaping FlutterResult) {
    guard !path.isEmpty, FileManager.default.fileExists(atPath: path),
      let top = topController()
    else {
      result(false)
      return
    }
    // 上一次的导出没有回调：先按取消返回
    exportDelegate?.cancel()
    let picker = UIDocumentPickerViewController(
      forExporting: [URL(fileURLWithPath: path)], asCopy: true)
    let delegate = IosInstallExportDelegate { saved in
      IosInstall.exportDelegate = nil
      result(saved)
    }
    exportDelegate = delegate
    picker.delegate = delegate
    top.present(picker, animated: true)
  }

  private static func openIn(_ path: String) -> Bool {
    guard !path.isEmpty, FileManager.default.fileExists(atPath: path),
      let view = topController()?.view
    else {
      return false
    }
    let controller = UIDocumentInteractionController(url: URL(fileURLWithPath: path))
    interaction = controller
    // iPad 上菜单要有一个弹出的位置，放在屏幕中间
    let anchor = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
    return controller.presentOpenInMenu(from: anchor, in: view, animated: true)
  }

  private static func excludeFromBackup(_ path: String) -> Bool {
    guard !path.isEmpty else { return false }
    var url = URL(fileURLWithPath: path)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try url.setResourceValues(values)
      return true
    } catch {
      return false
    }
  }

  /// 最上层的界面：弹出的界面要从它弹出
  private static func topController() -> UIViewController? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.session.role == .windowApplication }
      .flatMap { $0.windows }
    let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first
    var top = window?.rootViewController
    while let next = top?.presentedViewController {
      top = next
    }
    return top
  }
}

/// 导出界面的结果：选好位置为 true，取消为 false，只回调一次
final class IosInstallExportDelegate: NSObject, UIDocumentPickerDelegate {
  private var done: ((Bool) -> Void)?

  init(done: @escaping (Bool) -> Void) {
    self.done = done
  }

  func cancel() {
    finish(false)
  }

  private func finish(_ saved: Bool) {
    let callback = done
    done = nil
    callback?(saved)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finish(!urls.isEmpty)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finish(false)
  }
}
