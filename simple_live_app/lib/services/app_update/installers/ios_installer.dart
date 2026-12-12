import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:simple_live_app/app/log.dart';
import 'package:simple_live_app/i18n/i18n.dart';
import 'package:simple_live_app/services/app_update/installers/install_common.dart';
import 'package:simple_live_app/services/app_update/installers/ios_install_host.dart';
import 'package:simple_live_app/services/app_update/release_models.dart';
import 'package:simple_live_app/services/local_storage_service.dart';

/// iOS 的 IPA 交给谁装
enum IosInstallTarget {
  /// 按本 App 的安装来源交给对应的工具
  auto,
  trollStore,
  altStore,
  sideStore,

  /// 存到 LiveContainer 的文件夹，回到 LiveContainer 安装
  liveContainer,

  /// 存到“文件”，用户自行选择工具
  files,

  /// 系统的分享（用其他应用打开下载好的文件）
  share,
}

/// 选的安装方式，只存本机（SyncCompat.localOnlySettingKeys）
class IosInstallSetting {
  IosInstallSetting._();

  static const String kKey = "AppUpdateIosInstallTarget";

  static final Rx<IosInstallTarget> _value = IosInstallTarget.auto.obs;
  static bool _loaded = false;

  static LocalStorageService? get _storage =>
      Get.isRegistered<LocalStorageService>()
          ? LocalStorageService.instance
          : null;

  static Rx<IosInstallTarget> get value {
    if (!_loaded) {
      _loaded = true;
      _value.value = parse(_storage?.getValue<String>(kKey, ""));
    }
    return _value;
  }

  static Future<void> set(IosInstallTarget target) async {
    _loaded = true;
    _value.value = target;
    await _storage?.setValue<String>(kKey, target.name);
  }

  static IosInstallTarget parse(String? text) => IosInstallTarget.values
      .firstWhere((e) => e.name == text, orElse: () => IosInstallTarget.auto);

  @visibleForTesting
  static void reset() {
    _loaded = false;
    _value.value = IosInstallTarget.auto;
  }
}

/// 安装链接都没打开（或者没有可试的链接）时怎么办
enum IosFallback {
  /// 存到本 App 的 Documents/Update，弹对话框
  saveFile,

  /// 存到 LiveContainer 的文件夹，弹对话框
  liveContainer,

  /// 系统分享
  share,
}

/// 这一次怎么交给安装工具
class IosInstallPlan {
  /// 依次打开的安装链接的 scheme
  final List<String> schemes;

  /// 打开前先查 canOpenURL
  final bool checkFirst;
  final IosFallback fallback;

  /// 手动选的工具和安装来源不一致：先确认
  final bool confirm;

  /// 来源不明时对话框里列出的工具（只列出能打开的）
  final List<IosInstallTarget> offers;

  const IosInstallPlan({
    this.schemes = const [],
    this.checkFirst = false,
    this.fallback = IosFallback.saveFile,
    this.confirm = false,
    this.offers = const [],
  });

  /// 按选的方式和安装来源决定。自动时只交给安装本 App 的那个工具，不按固定顺序试，
  /// 检测到 TrollStore 时打开 apple-magnifier（没有 TrollStore 的设备上它打开的是“放大器”）
  static IosInstallPlan of(IosInstallTarget target, IosInstallSource source) {
    var detected = IosInstaller.targetFor(source);
    var save = source == IosInstallSource.liveContainer
        ? IosFallback.liveContainer
        : IosFallback.saveFile;
    switch (target) {
      case IosInstallTarget.auto:
        return switch (source) {
          IosInstallSource.liveContainer =>
            const IosInstallPlan(fallback: IosFallback.liveContainer),
          IosInstallSource.unknown => const IosInstallPlan(
              offers: [IosInstallTarget.altStore, IosInstallTarget.sideStore],
            ),
          // 放大器也会让 canOpenURL 为 true，查了没有意义
          IosInstallSource.trollStore => IosInstallPlan(
              schemes: IosInstaller.schemesFor(IosInstallTarget.trollStore),
            ),
          _ => IosInstallPlan(
              schemes: IosInstaller.schemesFor(detected!),
              checkFirst: true,
            ),
        };
      case IosInstallTarget.share:
        return const IosInstallPlan(fallback: IosFallback.share);
      case IosInstallTarget.files:
        return IosInstallPlan(fallback: save);
      default:
        return IosInstallPlan(
          schemes: IosInstaller.schemesFor(target),
          fallback: save,
          confirm: detected != null && detected != target,
        );
    }
  }
}

/// 存给用户的安装包放在哪、在“文件”App 里怎么找到
class IosPackagePlace {
  final String path;
  final String folder;

  /// “文件”里“我的 iPhone”下面的各级名字，最后一级是文件名
  final List<String> shown;
  const IosPackagePlace(this.path, this.folder, this.shown);

  /// 文件 › 我的 iPhone › … › 文件名
  String shownText(String device) => [
        "文件##app".t,
        "我的 {device}".tf({"device": device}),
        ...shown,
      ].join(" › ");
}

/// 交给用户的安装包的位置
class IosInstallPaths {
  IosInstallPaths._();

  static const String updateFolder = "Update";

  /// 本 App 的 Documents/Update
  static String updateDir(String documentsDir) =>
      p.join(documentsDir, updateFolder);

  /// 普通安装：“文件”里是“我的 iPhone › {App 名} › Update”
  static IosPackagePlace documents(
    String documentsDir,
    String name, {
    required String appName,
  }) {
    var folder = updateDir(documentsDir);
    return IosPackagePlace(
        p.join(folder, name), folder, [appName, updateFolder, name]);
  }

  /// LiveContainer 自己的 Documents：“文件”里的“我的 iPhone › LiveContainer”
  static String liveContainerRoot(String lcHome) => p.join(lcHome, "Documents");

  static IosPackagePlace liveContainer(String lcHome, String name) {
    var folder = liveContainerRoot(lcHome);
    return IosPackagePlace(
        p.join(folder, name), folder, ["LiveContainer", name]);
  }

  /// 在 LiveContainer 里运行时本 App 的 Documents/Update。
  /// HOME 是 <LiveContainer 的 Documents>/Data/Application/<UUID>
  static IosPackagePlace liveContainerGuest(String documentsDir, String name) {
    var folder = updateDir(documentsDir);
    var uuid = p.basename(p.dirname(documentsDir));
    return IosPackagePlace(p.join(folder, name), folder, [
      "LiveContainer",
      "Data",
      "Application",
      uuid,
      "Documents",
      updateFolder,
      name,
    ]);
  }

  /// 在“文件”App 里打开文件夹（Apple 未公开的 scheme，Feather 也这样用）
  static Uri folderUri(String dir) =>
      Uri(scheme: "shareddocuments", host: "", path: dir);

  /// 回到 LiveContainer 主界面（LiveContainer 会先问是否结束本 App）
  static Uri liveContainerHome(String scheme) => Uri(
        scheme: scheme,
        host: "livecontainer-launch",
        queryParameters: {"bundle-name": "ui"},
      );
}

/// iOS：未签名的 IPA 不能自己装。按本 App 的安装来源交给 TrollStore / AltStore / SideStore
/// 的安装链接；在 LiveContainer 里运行、链接打不开时把安装包存到“文件”里，由用户自己装。
/// 要登录的仓库的下载链接几分钟内有效，在打开安装工具前一刻再取
class IosInstaller implements UpdateInstaller {
  IosInstaller({
    this.host = const IosInstallHost(),
    IosInstallTarget Function()? target,
  }) : _target = target ?? (() => IosInstallSetting.value.value);

  final IosInstallHost host;
  final IosInstallTarget Function() _target;

  static const String magnifier = "apple-magnifier";

  @override
  bool get canInstallInApp => false;

  @override
  String get installNote => "下载完成后交给 TrollStore 等工具安装".t;

  @override
  ReleaseAsset? pickAsset(List<ReleaseAsset> assets) =>
      pickAssetBySuffix(assets, const ["-ios-arm64-unsigned.ipa"]);

  /// 各工具的安装链接的 scheme，按顺序试
  static List<String> schemesFor(IosInstallTarget target) => switch (target) {
        IosInstallTarget.trollStore => const [magnifier],
        // altstore-classic 是 AltStore 经典版 2.3 起的 scheme，可避开欧盟的 AltStore PAL
        IosInstallTarget.altStore => const ["altstore-classic", "altstore"],
        IosInstallTarget.sideStore => const ["sidestore"],
        _ => const [],
      };

  /// 安装链接：下载地址整段编码（安装工具用 queryItems 解码一次）
  static Uri storeUrl(String scheme, String ipaUrl) =>
      Uri.parse("$scheme://install?url=${Uri.encodeComponent(ipaUrl)}");

  static IosInstallTarget? targetFor(IosInstallSource source) =>
      switch (source) {
        IosInstallSource.trollStore => IosInstallTarget.trollStore,
        IosInstallSource.altStore => IosInstallTarget.altStore,
        IosInstallSource.sideStore => IosInstallTarget.sideStore,
        IosInstallSource.liveContainer => IosInstallTarget.liveContainer,
        IosInstallSource.unknown => null,
      };

  static String targetName(IosInstallTarget target) => switch (target) {
        IosInstallTarget.auto => "自动".t,
        IosInstallTarget.trollStore => "TrollStore",
        IosInstallTarget.altStore => "AltStore",
        IosInstallTarget.sideStore => "SideStore",
        IosInstallTarget.liveContainer => "LiveContainer",
        IosInstallTarget.files => "存储到“文件”".t,
        IosInstallTarget.share => "分享".t,
      };

  static String _schemeName(String scheme) => switch (scheme) {
        magnifier => "TrollStore",
        "sidestore" => "SideStore",
        _ => "AltStore",
      };

  /// 手动选的工具和安装来源不一致时的提示
  static String confirmText(IosInstallSource source, IosInstallTarget target) =>
      "本 App 由 {source} 安装，交给 {target} 会装成另一个 App，数据不互通。".tf({
        "source": targetName(targetFor(source) ?? IosInstallTarget.auto),
        "target": targetName(target),
      });

  static String get _trollStoreHint =>
      "如果打开的是“放大器”，请在 TrollStore 设置中开启 URL Scheme".t;

  /// 交给安装工具的下载地址。[tempUrl] 取要登录的仓库的临时链接，出错时返回 null；
  /// 没有 [tempUrl] 或它返回 null（公开仓库）时用网页上的下载地址
  static Future<String?> resolveUrl(
    ReleaseAsset asset,
    Future<String?> Function()? tempUrl,
  ) async {
    if (tempUrl != null) {
      try {
        var url = await tempUrl();
        if (url != null) {
          return url;
        }
      } catch (e) {
        Log.w("换临时下载链接失败：$e");
        return null;
      }
    }
    return asset.browserUrl.isEmpty ? null : asset.browserUrl;
  }

  @override
  Future<void> install(
    String filePath,
    ReleaseAsset asset, {
    required String version,
    Future<String?> Function()? tempUrl,
  }) async {
    var env = await host.env();
    var target = _target();
    var plan = IosInstallPlan.of(target, env.source);
    if (plan.confirm && !await host.confirm(confirmText(env.source, target))) {
      throw UpdateInstallCancelled("已取消安装".t);
    }
    if (await _handOver(plan.schemes, plan.checkFirst, asset, tempUrl)) {
      return;
    }
    switch (plan.fallback) {
      case IosFallback.share:
        await _shareOrFail(filePath);
        break;
      case IosFallback.liveContainer:
        await _liveContainer(env, filePath, asset);
        break;
      case IosFallback.saveFile:
        await _saveFile(
          filePath,
          asset,
          tempUrl,
          trollStoreHint: plan.schemes.contains(magnifier),
          offers: plan.offers,
        );
        break;
    }
  }

  /// 依次打开 [schemes] 的安装链接，打开一个即返回 true。每个链接打开前再取一次下载地址
  Future<bool> _handOver(
    List<String> schemes,
    bool checkFirst,
    ReleaseAsset asset,
    Future<String?> Function()? tempUrl,
  ) async {
    for (var scheme in schemes) {
      var url = await resolveUrl(asset, tempUrl);
      if (url == null) {
        return false;
      }
      var uri = storeUrl(scheme, url);
      try {
        if (checkFirst && !await host.canOpen(uri)) {
          continue;
        }
        if (await host.open(uri)) {
          host.toast([
            "已交给 {name}，装好后重新打开本 App".tf({"name": _schemeName(scheme)}),
            if (scheme == magnifier) _trollStoreHint,
          ].join("\n"));
          return true;
        }
      } catch (e) {
        Log.w("打开 $scheme 失败：$e");
      }
    }
    return false;
  }

  /// 存到 Documents/Update，对话框写明位置
  Future<void> _saveFile(
    String filePath,
    ReleaseAsset asset,
    Future<String?> Function()? tempUrl, {
    bool trollStoreHint = false,
    List<IosInstallTarget> offers = const [],
  }) async {
    var place = IosInstallPaths.documents(
      await host.documentsDir(),
      asset.name,
      appName: host.appName,
    );
    try {
      await _copy(filePath, place, only: true);
    } catch (e) {
      Log.w("安装包存到 Documents/Update 失败：$e");
      return _shareOrFail(filePath);
    }
    var available = <IosInstallTarget>[];
    for (var store in offers) {
      if (await _canOpenAny(schemesFor(store))) {
        available.add(store);
      }
    }
    var device = await host.deviceModel();
    await host.showDialog(IosInstallDialog(
      title: "安装包已保存".t,
      text: [
        "位置：{path}".tf({"path": place.shownText(device)}),
        "请用当初安装本 App 的工具打开它。换用其他工具会装成另一个 App，数据不互通。".t,
        if (trollStoreHint) _trollStoreHint,
      ].join("\n"),
      actions: [
        for (var store in available)
          IosDialogAction(
            "交给 {name}".tf({"name": targetName(store)}),
            () => _handOver(schemesFor(store), true, asset, tempUrl),
          ),
        IosDialogAction("用其他应用打开".t, () => _openIn(place.path)),
        IosDialogAction("存储到“文件”".t, () => _export(place.path)),
        IosDialogAction("打开文件夹".t, () => _openFolder(place.folder)),
      ],
    ));
  }

  /// 在 LiveContainer 里：存到 LiveContainer 的根目录（写不进去时存到本 App 的 Documents/Update），
  /// 由用户回到 LiveContainer 选文件、选“替换”。不用安装链接：sidestore 等会装成独立的 App，
  /// livecontainer://install 在本 App 运行时只提示重启
  Future<void> _liveContainer(
    IosInstallEnv env,
    String filePath,
    ReleaseAsset asset,
  ) async {
    IosPackagePlace? saved;
    if (env.lcHome.isNotEmpty) {
      var root = IosInstallPaths.liveContainer(env.lcHome, asset.name);
      try {
        await _copy(filePath, root);
        saved = root;
      } catch (e) {
        Log.w("安装包存到 LiveContainer 文件夹失败：$e");
      }
    }
    if (saved == null) {
      var guest = IosInstallPaths.liveContainerGuest(
          await host.documentsDir(), asset.name);
      try {
        await _copy(filePath, guest, only: true);
        saved = guest;
      } catch (e) {
        Log.w("安装包存到 Documents/Update 失败：$e");
        return _shareOrFail(filePath);
      }
    }
    var place = saved;
    var device = await host.deviceModel();
    await host.showDialog(IosInstallDialog(
      title: "在 LiveContainer 中更新".t,
      text: [
        "位置：{path}".tf({"path": place.shownText(device)}),
        "回到 LiveContainer 主界面，点右上角的 +，选择这个文件，再选“替换 {app}”。数据会保留。"
            .tf({"app": host.appName}),
      ].join("\n"),
      actions: [
        IosDialogAction(
          "回到 LiveContainer".t,
          () => _openUri(
              IosInstallPaths.liveContainerHome(env.lcScheme), "LiveContainer"),
        ),
        IosDialogAction("打开文件夹".t, () => _openFolder(place.folder)),
        IosDialogAction("存储到“文件”".t, () => _export(place.path)),
      ],
    ));
  }

  /// 拷一份到 [place]，不进 iCloud 备份。[only] 时删掉文件夹里别的安装包
  Future<void> _copy(
    String filePath,
    IosPackagePlace place, {
    bool only = false,
  }) async {
    var dir = Directory(place.folder);
    await dir.create(recursive: true);
    if (only) {
      await for (var entry in dir.list(followLinks: false)) {
        if (entry is File &&
            entry.path.toLowerCase().endsWith(".ipa") &&
            !p.equals(entry.path, place.path)) {
          try {
            await entry.delete();
          } catch (_) {}
        }
      }
    }
    await File(filePath).copy(place.path);
    try {
      if (!await host.excludeFromBackup(place.path)) {
        Log.w("安装包未能排除出 iCloud 备份");
      }
    } catch (e) {
      Log.w("安装包未能排除出 iCloud 备份：$e");
    }
  }

  Future<bool> _canOpenAny(List<String> schemes) async {
    for (var scheme in schemes) {
      try {
        if (await host.canOpen(Uri(scheme: scheme, host: "install"))) {
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// 拷贝失败时用系统分享交出缓存里的那份；分享也打不开时报错
  Future<void> _shareOrFail(String filePath) async {
    try {
      await host.share(filePath);
    } catch (e) {
      Log.w("分享安装包失败：$e");
      throw UpdateInstallError(
          "没能交给安装工具：{e}。可以到 Releases 页面下载安装包".tf({"e": e}));
    }
  }

  Future<bool> _openIn(String path) async {
    try {
      if (!await host.openIn(path)) {
        host.toast("没有可以打开安装包的应用".t);
      }
    } catch (e) {
      Log.w("用其他应用打开失败：$e");
      host.toast("没有可以打开安装包的应用".t);
    }
    return false;
  }

  Future<bool> _export(String path) async {
    try {
      await host.exportFile(path);
    } catch (e) {
      Log.w("存储到“文件”失败：$e");
      host.toast("操作失败：{e}".tf({"e": e}));
    }
    return false;
  }

  Future<bool> _openFolder(String dir) async {
    try {
      if (await host.open(IosInstallPaths.folderUri(dir))) {
        return false;
      }
    } catch (e) {
      Log.w("打开文件夹失败：$e");
    }
    host.toast("无法打开文件夹".t);
    return false;
  }

  Future<bool> _openUri(Uri uri, String name) async {
    try {
      if (await host.open(uri)) {
        return false;
      }
    } catch (e) {
      Log.w("打开 $name 失败：$e");
    }
    host.toast("无法打开 {name}".tf({"name": name}));
    return false;
  }

  /// 启动时清理已经装上的版本的安装包：缓存里的、Documents/Update 里的、
  /// LiveContainer 根目录里的。顺带把安装来源记进日志
  static Future<void> cleanLeftovers({
    required String version,
    String build = "",
    IosInstallHost host = const IosInstallHost(),
  }) async {
    try {
      var env = await host.env();
      await UpdateLeftovers.clean(
        downloadDir: await UpdatePaths.downloadDir(),
        packageDirs: [
          Directory(IosInstallPaths.updateDir(await host.documentsDir())),
        ],
        sharedDir: env.lcHome.isEmpty
            ? null
            : Directory(IosInstallPaths.liveContainerRoot(env.lcHome)),
        version: version,
        build: build,
      );
    } catch (e) {
      Log.w("清理以前的更新留下的文件失败：$e");
    }
  }
}
