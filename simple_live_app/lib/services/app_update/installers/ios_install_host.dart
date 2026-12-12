import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/app/utils.dart';
import 'package:simple_live_app/i18n/i18n.dart';
import 'package:url_launcher/url_launcher.dart';

/// 本 App 由谁安装（原生 detect 的结果）
enum IosInstallSource {
  liveContainer,
  trollStore,
  sideStore,
  altStore,
  unknown
}

/// 安装来源，以及在 LiveContainer 里运行时的信息
class IosInstallEnv {
  final IosInstallSource source;
  final String bundleId;

  /// AltStore、SideStore（0.6.4 及以前）写入的原 bundle id
  final String altBundleId;
  final bool trollStoreLite;

  /// LiveContainer 本身的 HOME，其 Documents 即“文件”里的“我的 iPhone › LiveContainer”
  final String lcHome;

  /// LiveContainer 的 URL scheme（多开的实例为 livecontainer2 等）
  final String lcScheme;

  /// 在 LiveContainer 的多任务进程里运行
  final bool lcLiveProcess;

  /// LiveContainer 的共享 App（数据在 App Group 里）
  final bool lcShared;

  const IosInstallEnv({
    this.source = IosInstallSource.unknown,
    this.bundleId = "",
    this.altBundleId = "",
    this.trollStoreLite = false,
    this.lcHome = "",
    this.lcScheme = "livecontainer",
    this.lcLiveProcess = false,
    this.lcShared = false,
  });

  static const IosInstallEnv unknown = IosInstallEnv();

  factory IosInstallEnv.fromMap(Map<Object?, Object?> map) {
    String text(String key) => map[key] is String ? map[key] as String : "";
    var scheme = text("lcScheme");
    return IosInstallEnv(
      source: IosInstallSource.values.firstWhere(
        (e) => e.name == map["source"],
        orElse: () => IosInstallSource.unknown,
      ),
      bundleId: text("bundleId"),
      altBundleId: text("altBundleId"),
      trollStoreLite: map["trollStoreLite"] == true,
      lcHome: text("lcHome"),
      lcScheme: scheme.isEmpty ? "livecontainer" : scheme,
      lcLiveProcess: map["lcLiveProcess"] == true,
      lcShared: map["lcShared"] == true,
    );
  }

  /// 日志里的一行
  @override
  String toString() => [
        source.name,
        if (trollStoreLite) "lite",
        "bundleId=$bundleId",
        if (altBundleId.isNotEmpty) "altBundleId=$altBundleId",
        if (source == IosInstallSource.liveContainer) ...[
          "lcHome=$lcHome",
          "lcScheme=$lcScheme",
          "lcLiveProcess=$lcLiveProcess",
          "lcShared=$lcShared",
        ],
      ].join(", ");
}

/// 对话框里的一个按钮：[onTap] 返回 true 时关闭对话框
class IosDialogAction {
  final String label;
  final Future<bool> Function() onTap;
  const IosDialogAction(this.label, this.onTap);
}

/// 安装包存好后的对话框（“关闭”按钮另加）
class IosInstallDialog {
  final String title;
  final String text;
  final List<IosDialogAction> actions;
  const IosInstallDialog({
    required this.title,
    required this.text,
    required this.actions,
  });

  static Future<void> show(IosInstallDialog dialog) async {
    await Get.dialog(
      AlertDialog(
        title: Text(dialog.title),
        content: SingleChildScrollView(child: SelectableText(dialog.text)),
        actions: [
          for (var action in dialog.actions)
            TextButton(
              onPressed: () async {
                if (await action.onTap()) {
                  Get.back();
                }
              },
              child: Text(action.label),
            ),
          TextButton(
            onPressed: () => Get.back(),
            child: Text("关闭".t),
          ),
        ],
      ),
    );
  }
}

/// iOS 更新用到的系统功能和对话框（原生部分在 ios/Runner/IosInstall.swift）。
/// 测试里换成假的
class IosInstallHost {
  const IosInstallHost();

  static const MethodChannel channel = MethodChannel("simple_live/ios_install");

  static Future<IosInstallEnv>? _env;

  /// 安装来源：一个进程只查一次，结果记进日志。通道不可用时按来源不明处理
  Future<IosInstallEnv> env() => _env ??= _detect();

  static Future<IosInstallEnv> _detect() async {
    var env = IosInstallEnv.unknown;
    try {
      var map = await channel.invokeMapMethod<Object?, Object?>("detect");
      if (map != null) {
        env = IosInstallEnv.fromMap(map);
      }
    } catch (e) {
      Log.w("判断 iOS 安装来源失败：$e");
    }
    Log.i("iOS 安装来源：$env");
    return env;
  }

  Future<String> documentsDir() async =>
      (await getApplicationDocumentsDirectory()).path;

  /// “文件”里本机的名字：iPhone 或 iPad
  Future<String> deviceModel() async {
    try {
      var model = (await DeviceInfoPlugin().iosInfo).model;
      return model.startsWith("iPad") ? "iPad" : "iPhone";
    } catch (_) {
      return "iPhone";
    }
  }

  /// 本 App 在桌面和“文件”里显示的名字
  String get appName {
    try {
      var name = Utils.packageInfo.appName;
      return name.isEmpty ? "Simple Live" : name;
    } catch (_) {
      return "Simple Live";
    }
  }

  Future<bool> canOpen(Uri uri) => canLaunchUrl(uri);

  Future<bool> open(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  /// 存储到“文件”（用户选位置）；取消时为 false
  Future<bool> exportFile(String path) => _call("exportFile", path);

  /// 用其他应用打开；没有能打开的应用时为 false
  Future<bool> openIn(String path) => _call("openIn", path);

  /// 不进 iCloud 备份
  Future<bool> excludeFromBackup(String path) =>
      _call("excludeFromBackup", path);

  static Future<bool> _call(String method, String path) async =>
      await channel.invokeMethod<bool>(method, {"path": path}) ?? false;

  /// 系统分享
  Future<void> share(String path) async {
    // iPad 上分享面板要有一个弹出的位置，放在屏幕中间
    var dispatcher = WidgetsBinding.instance.platformDispatcher;
    var view = dispatcher.implicitView ?? dispatcher.views.first;
    var size = view.physicalSize / view.devicePixelRatio;
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path)],
        sharePositionOrigin: Rect.fromCenter(
          center: Offset(size.width / 2, size.height / 2),
          width: 1,
          height: 1,
        ),
      ),
    );
  }

  Future<bool> confirm(String text) => Utils.showAlertDialog(
        text,
        title: "换用其他安装工具".t,
        confirm: "继续安装".t,
      );

  Future<void> showDialog(IosInstallDialog dialog) =>
      IosInstallDialog.show(dialog);

  void toast(String text) => SmartDialog.showToast(text);

  @visibleForTesting
  static void reset() => _env = null;
}
