import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:simple_live_app/services/app_update/installers/install_common.dart';
import 'package:simple_live_app/services/app_update/installers/ios_install_host.dart';
import 'package:simple_live_app/services/app_update/installers/ios_installer.dart';
import 'package:simple_live_app/services/app_update/installers/update_settings_tiles.dart';
import 'package:simple_live_app/services/app_update/release_models.dart';
import 'package:simple_live_app/services/sync_compat.dart';

/// iOS 更新：按安装来源交给哪个工具、链接的编码、存给用户的安装包放在哪
void main() {
  const name = "simple_live_N-1.27.13-b60-abcdef0-ios-arm64-unsigned.ipa";
  const browser = "https://github.com/o/r/releases/download/v1.27.13/$name";
  const asset = ReleaseAsset(
    name: name,
    size: 3,
    digest: "",
    apiUrl: "https://api.github.com/repos/o/r/releases/assets/1",
    browserUrl: browser,
  );
  // 要登录的仓库的临时链接：带 &、%、+、=
  const temp = "https://release-assets.githubusercontent.com/"
      "github-production-release-asset/1/u?sp=r&se=2026-12-12T10%3A43%3A00Z"
      "&rscd=attachment%3B+filename%3Da.ipa&sig=ab%2Bc%2F%3D&jwt=x.y+z";
  const stores = [
    "apple-magnifier",
    "altstore-classic",
    "altstore",
    "sidestore"
  ];

  group("安装链接", () {
    test("下载地址整段编码：带 &、%、+、= 的临时链接，安装工具解码一次后原样还原", () {
      for (var scheme in stores) {
        var uri = IosInstaller.storeUrl(scheme, temp);
        expect(uri.toString(),
            "$scheme://install?url=${Uri.encodeComponent(temp)}");
        expect(uri.scheme, scheme);
        expect(uri.host, "install");
        // 安装工具用 queryItems 取 url：只有这一项
        expect(uri.queryParametersAll.keys, ["url"]);
        expect(uri.queryParameters["url"], temp);
        var raw = uri.query.substring("url=".length);
        for (var c in ["&", "+", "=", "?"]) {
          expect(raw, isNot(contains(c)), reason: "$scheme $c");
        }
        // queryItems 不把 + 当空格，解码一次
        expect(Uri.decodeComponent(raw), temp);
      }
    });

    test("各工具的 scheme：AltStore 先试 altstore-classic；别的方式没有链接", () {
      expect(IosInstaller.schemesFor(IosInstallTarget.trollStore),
          ["apple-magnifier"]);
      expect(IosInstaller.schemesFor(IosInstallTarget.altStore),
          ["altstore-classic", "altstore"]);
      expect(
          IosInstaller.schemesFor(IosInstallTarget.sideStore), ["sidestore"]);
      for (var target in [
        IosInstallTarget.auto,
        IosInstallTarget.liveContainer,
        IosInstallTarget.files,
        IosInstallTarget.share,
      ]) {
        expect(IosInstaller.schemesFor(target), isEmpty, reason: target.name);
      }
    });
  });

  group("自动按安装来源", () {
    IosInstallPlan auto(IosInstallSource source) =>
        IosInstallPlan.of(IosInstallTarget.auto, source);

    test("每种来源的计划", () {
      var troll = auto(IosInstallSource.trollStore);
      expect(troll.schemes, ["apple-magnifier"]);
      // 放大器也会让 canOpenURL 为真，不查
      expect(troll.checkFirst, isFalse);
      expect(troll.fallback, IosFallback.saveFile);

      var alt = auto(IosInstallSource.altStore);
      expect(alt.schemes, ["altstore-classic", "altstore"]);
      expect(alt.checkFirst, isTrue);
      expect(alt.fallback, IosFallback.saveFile);

      var side = auto(IosInstallSource.sideStore);
      expect(side.schemes, ["sidestore"]);
      expect(side.checkFirst, isTrue);
      expect(side.fallback, IosFallback.saveFile);

      var lc = auto(IosInstallSource.liveContainer);
      expect(lc.schemes, isEmpty);
      expect(lc.fallback, IosFallback.liveContainer);
      expect(lc.offers, isEmpty);

      var unknown = auto(IosInstallSource.unknown);
      expect(unknown.schemes, isEmpty);
      expect(unknown.fallback, IosFallback.saveFile);
      expect(unknown.offers,
          [IosInstallTarget.altStore, IosInstallTarget.sideStore]);

      for (var source in IosInstallSource.values) {
        expect(auto(source).confirm, isFalse, reason: source.name);
      }
    });

    test("没检测到 TrollStore 时不用 apple-magnifier，也不列出 TrollStore", () {
      for (var source in IosInstallSource.values) {
        if (source == IosInstallSource.trollStore) {
          continue;
        }
        expect(auto(source).schemes, isNot(contains("apple-magnifier")),
            reason: source.name);
        expect(
            auto(source).offers, isNot(contains(IosInstallTarget.trollStore)),
            reason: source.name);
      }
    });

    test("手动选的工具和安装来源不一致：先确认；一致、来源不明、存文件、分享不问", () {
      bool confirm(IosInstallTarget target, IosInstallSource source) =>
          IosInstallPlan.of(target, source).confirm;
      expect(confirm(IosInstallTarget.trollStore, IosInstallSource.altStore),
          isTrue);
      expect(confirm(IosInstallTarget.altStore, IosInstallSource.trollStore),
          isTrue);
      expect(
          confirm(IosInstallTarget.sideStore, IosInstallSource.liveContainer),
          isTrue);
      expect(
          confirm(IosInstallTarget.liveContainer, IosInstallSource.sideStore),
          isTrue);
      expect(confirm(IosInstallTarget.altStore, IosInstallSource.altStore),
          isFalse);
      expect(confirm(IosInstallTarget.trollStore, IosInstallSource.unknown),
          isFalse);
      for (var source in IosInstallSource.values) {
        expect(confirm(IosInstallTarget.files, source), isFalse);
        expect(confirm(IosInstallTarget.share, source), isFalse);
      }
      var text = IosInstaller.confirmText(
          IosInstallSource.altStore, IosInstallTarget.trollStore);
      expect(text, allOf(contains("AltStore"), contains("TrollStore")));
      expect(text, contains("另一个 App"));
    });

    test("在 LiveContainer 里存文件、手动选的工具打不开时都走 LiveContainer 的文件夹", () {
      for (var target in [
        IosInstallTarget.files,
        IosInstallTarget.sideStore,
        IosInstallTarget.liveContainer,
      ]) {
        expect(
          IosInstallPlan.of(target, IosInstallSource.liveContainer).fallback,
          IosFallback.liveContainer,
          reason: target.name,
        );
      }
      // 不在 LiveContainer 里选了 LiveContainer：存到本 App 的文件夹
      expect(
        IosInstallPlan.of(
                IosInstallTarget.liveContainer, IosInstallSource.altStore)
            .fallback,
        IosFallback.saveFile,
      );
      expect(
        IosInstallPlan.of(IosInstallTarget.share, IosInstallSource.altStore)
            .fallback,
        IosFallback.share,
      );
    });
  });

  group("位置", () {
    const docs = "/var/mobile/Containers/Data/Application/AAAA/Documents";

    test("普通安装：Documents/Update，“文件”里是 我的 iPhone › App 名 › Update", () {
      var place = IosInstallPaths.documents(docs, name, appName: "Simple Live");
      expect(place.path, p.join(docs, "Update", name));
      expect(place.folder, p.join(docs, "Update"));
      expect(place.shownText("iPhone"),
          "文件 › 我的 iPhone › Simple Live › Update › $name");
      expect(place.shownText("iPad"), contains("我的 iPad › "));
    });

    test("LiveContainer：根目录在 LiveContainer 的 Documents；写不进去时用本 App 的，写明 UUID",
        () {
      const lcHome = "/var/mobile/Containers/Data/Application/LC";
      var root = IosInstallPaths.liveContainer(lcHome, name);
      expect(root.path, p.join(lcHome, "Documents", name));
      expect(root.folder, p.join(lcHome, "Documents"));
      expect(
          root.shownText("iPhone"), "文件 › 我的 iPhone › LiveContainer › $name");
      const guestDocs =
          "$lcHome/Documents/Data/Application/1234-ABCD/Documents";
      var guest = IosInstallPaths.liveContainerGuest(guestDocs, name);
      expect(guest.path, p.join(guestDocs, "Update", name));
      expect(
        guest.shownText("iPhone"),
        "文件 › 我的 iPhone › LiveContainer › Data › Application › 1234-ABCD"
        " › Documents › Update › $name",
      );
    });

    test("打开文件夹、回到 LiveContainer 的链接", () {
      expect(IosInstallPaths.folderUri("$docs/Update").toString(),
          "shareddocuments://$docs/Update");
      expect(IosInstallPaths.folderUri("/var/a b").toString(),
          "shareddocuments:///var/a%20b");
      expect(IosInstallPaths.liveContainerHome("livecontainer").toString(),
          "livecontainer://livecontainer-launch?bundle-name=ui");
      expect(IosInstallPaths.liveContainerHome("livecontainer2").toString(),
          "livecontainer2://livecontainer-launch?bundle-name=ui");
    });
  });

  group("交给安装工具", () {
    late Directory base;
    late String ipa;
    late String docs;
    setUp(() {
      base = Directory.systemTemp.createTempSync("sl_ios_");
      ipa = p.join(base.path, "cache", "app_update", name);
      File(ipa)
        ..createSync(recursive: true)
        ..writeAsStringSync("ipa");
      docs = p.join(base.path, "docs");
      Directory(docs).createSync();
    });
    tearDown(() => base.deleteSync(recursive: true));

    Future<_FakeHost> run(
      IosInstallTarget target,
      _FakeHost host, {
      Future<String?> Function()? tempUrl,
    }) async {
      await IosInstaller(host: host, target: () => target)
          .install(ipa, asset, version: "1.27.13", tempUrl: tempUrl);
      return host;
    }

    test("AltStore 装的：altstore-classic 打不开时用 altstore；临时链接在每次打开前再取", () async {
      var count = 0;
      var host = await run(
        IosInstallTarget.auto,
        _FakeHost(
          docs: docs,
          env: const IosInstallEnv(source: IosInstallSource.altStore),
          canOpen: {"altstore"},
          opens: {"altstore"},
        ),
        tempUrl: () async => "$temp&n=${++count}",
      );
      expect(count, 2);
      expect(host.calls, [
        "can altstore-classic",
        "can altstore",
        "open altstore://install?url=${Uri.encodeComponent("$temp&n=2")}",
      ]);
      expect(host.toasts.single, contains("已交给 AltStore"));
      expect(host.dialogs, isEmpty);
    });

    test("TrollStore 装的：不查 canOpenURL，直接打开 apple-magnifier；公开仓库用网页上的下载地址",
        () async {
      var host = await run(
        IosInstallTarget.auto,
        _FakeHost(
          docs: docs,
          env: const IosInstallEnv(source: IosInstallSource.trollStore),
          opens: {"apple-magnifier"},
        ),
        tempUrl: () async => null,
      );
      expect(host.calls, [
        "open apple-magnifier://install?url=${Uri.encodeComponent(browser)}",
      ]);
      expect(
          host.toasts.single, allOf(contains("TrollStore"), contains("放大器")));
    });

    test("来源不明：不自动打开链接，存到 Documents/Update，列出能打开的 AltStore / SideStore",
        () async {
      var update = Directory(p.join(docs, "Update"))..createSync();
      var old = File(p.join(
          update.path, "simple_live_N-1.27.12-b1-x-ios-arm64-unsigned.ipa"))
        ..writeAsStringSync("old");
      var note = File(p.join(update.path, "note.txt"))..writeAsStringSync("x");
      var host = await run(
        IosInstallTarget.auto,
        _FakeHost(docs: docs, canOpen: {"sidestore"}, opens: {"sidestore"}),
        tempUrl: () async => temp,
      );
      expect(host.calls.where((e) => e.startsWith("open")), isEmpty);
      var saved = p.join(docs, "Update", name);
      expect(File(saved).readAsStringSync(), "ipa");
      expect(host.excluded, [saved]);
      expect(old.existsSync(), isFalse);
      expect(note.existsSync(), isTrue);
      // 缓存里那份留着（下次更新沿用）
      expect(File(ipa).existsSync(), isTrue);
      var dialog = host.dialogs.single;
      expect(dialog.title, "安装包已保存");
      expect(dialog.text,
          contains("文件 › 我的 iPhone › Simple Live › Update › $name"));
      expect(dialog.text, contains("另一个 App"));
      expect(dialog.text, isNot(contains("放大器")));
      expect(dialog.actions.map((e) => e.label),
          ["交给 SideStore", "用其他应用打开", "存储到“文件”", "打开文件夹"]);

      host.calls.clear();
      expect(await dialog.actions[0].onTap(), isTrue);
      expect(host.calls.last,
          "open sidestore://install?url=${Uri.encodeComponent(temp)}");
      expect(await dialog.actions[1].onTap(), isFalse);
      expect(host.calls.last, "openIn $saved");
      expect(host.toasts.last, "没有可以打开安装包的应用");
      expect(await dialog.actions[2].onTap(), isFalse);
      expect(host.calls.last, "export $saved");
      await dialog.actions[3].onTap();
      expect(host.calls.last, startsWith("open shareddocuments:///"));
    });

    test("TrollStore 的链接打不开：存文件，对话框里提示放大器", () async {
      var host = await run(
        IosInstallTarget.auto,
        _FakeHost(
          docs: docs,
          env: const IosInstallEnv(source: IosInstallSource.trollStore),
        ),
      );
      var dialog = host.dialogs.single;
      expect(dialog.text, contains("放大器"));
      expect(
          dialog.actions.map((e) => e.label), isNot(contains("交给 TrollStore")));
    });

    test("临时链接取不到：不打开链接，存文件", () async {
      var host = await run(
        IosInstallTarget.auto,
        _FakeHost(
          docs: docs,
          env: const IosInstallEnv(source: IosInstallSource.sideStore),
          canOpen: {"sidestore"},
          opens: {"sidestore"},
        ),
        tempUrl: () async => throw Exception("401"),
      );
      expect(host.calls.where((e) => e.startsWith("open")), isEmpty);
      expect(host.dialogs.single.title, "安装包已保存");
    });

    test("手动选的工具和来源不一致：先确认，取消时什么都不打开", () async {
      var host = _FakeHost(
        docs: docs,
        env: const IosInstallEnv(source: IosInstallSource.altStore),
        canOpen: stores.toSet(),
        opens: stores.toSet(),
        answer: false,
      );
      await expectLater(run(IosInstallTarget.trollStore, host),
          throwsA(isA<UpdateInstallCancelled>()));
      expect(host.confirms.single,
          allOf(contains("AltStore"), contains("TrollStore")));
      expect(host.calls, isEmpty);
      expect(host.dialogs, isEmpty);

      host.answer = true;
      await run(IosInstallTarget.trollStore, host);
      expect(host.calls.single, startsWith("open apple-magnifier://install"));

      // 和来源一致：不问
      host.confirms.clear();
      await run(IosInstallTarget.altStore, host);
      expect(host.confirms, isEmpty);
    });

    test("存不进去时用分享交出缓存里那份；分享也不行时报错，可以去 Releases 下载", () async {
      // Documents 是一个文件：建不了 Update 文件夹
      var blocked = p.join(base.path, "blocked");
      File(blocked).writeAsStringSync("x");
      var host = await run(IosInstallTarget.files, _FakeHost(docs: blocked));
      expect(host.shared, [ipa]);
      expect(host.dialogs, isEmpty);

      var failing = _FakeHost(docs: blocked, shareFails: true);
      await expectLater(
        run(IosInstallTarget.files, failing),
        throwsA(isA<UpdateInstallError>()
            .having((e) => e.message, "message", contains("Releases"))),
      );
    });

    test("选“分享”：直接分享缓存里的安装包", () async {
      var host = await run(
          IosInstallTarget.share,
          _FakeHost(
              docs: docs, canOpen: stores.toSet(), opens: stores.toSet()));
      expect(host.shared, [ipa]);
      expect(host.calls, isEmpty);
    });

    group("LiveContainer", () {
      late String lcHome;
      setUp(() {
        lcHome = p.join(base.path, "lc");
        Directory(p.join(lcHome, "Documents")).createSync(recursive: true);
      });

      test("不用任何安装链接：存到 LiveContainer 的根目录，回到 LiveContainer 主界面", () async {
        var host = await run(
          IosInstallTarget.auto,
          _FakeHost(
            docs: docs,
            env: IosInstallEnv(
              source: IosInstallSource.liveContainer,
              lcHome: lcHome,
              lcScheme: "livecontainer2",
            ),
            canOpen: stores.toSet(),
            opens: {...stores, "livecontainer2", "shareddocuments"},
          ),
          tempUrl: () async => temp,
        );
        expect(host.calls, isEmpty);
        var saved = p.join(lcHome, "Documents", name);
        expect(File(saved).readAsStringSync(), "ipa");
        expect(host.excluded, [saved]);
        expect(Directory(p.join(docs, "Update")).existsSync(), isFalse);
        var dialog = host.dialogs.single;
        expect(dialog.title, "在 LiveContainer 中更新");
        expect(dialog.text, contains("文件 › 我的 iPhone › LiveContainer › $name"));
        expect(dialog.text, contains("替换 Simple Live"));
        // 不提供“用其他应用打开”：选 LiveContainer 没有效果，选 SideStore 会多装一个 App
        expect(dialog.actions.map((e) => e.label),
            ["回到 LiveContainer", "打开文件夹", "存储到“文件”"]);
        await dialog.actions[0].onTap();
        expect(host.calls.last,
            "open livecontainer2://livecontainer-launch?bundle-name=ui");
        await dialog.actions[1].onTap();
        expect(host.calls.last, startsWith("open shareddocuments:///"));
        await dialog.actions[2].onTap();
        expect(host.calls.last, "export $saved");
        expect(host.calls.where((e) => e.contains("install?url=")), isEmpty);
      });

      test("LiveContainer 的文件夹写不进去：存到本 App 的 Documents/Update，写明带 UUID 的位置",
          () async {
        var blocked = p.join(base.path, "lc-file");
        File(blocked).writeAsStringSync("x");
        var guestDocs = p.join(lcHome, "Documents", "Data", "Application",
            "1234-ABCD", "Documents");
        Directory(guestDocs).createSync(recursive: true);
        var host = await run(
          IosInstallTarget.auto,
          _FakeHost(
            docs: guestDocs,
            env: IosInstallEnv(
              source: IosInstallSource.liveContainer,
              lcHome: blocked,
            ),
          ),
        );
        expect(File(p.join(guestDocs, "Update", name)).existsSync(), isTrue);
        expect(
          host.dialogs.single.text,
          contains("LiveContainer › Data › Application › 1234-ABCD"
              " › Documents › Update › $name"),
        );
      });

      test("没有 LiveContainer 的 HOME：同样存到本 App 的 Documents/Update", () async {
        var host = await run(
          IosInstallTarget.files,
          _FakeHost(
            docs: docs,
            env: const IosInstallEnv(source: IosInstallSource.liveContainer),
          ),
        );
        expect(File(p.join(docs, "Update", name)).existsSync(), isTrue);
        expect(host.dialogs.single.title, "在 LiveContainer 中更新");
      });

      test("手动选 SideStore：先确认会装成另一个 App", () async {
        var host = _FakeHost(
          docs: docs,
          env: IosInstallEnv(
            source: IosInstallSource.liveContainer,
            lcHome: lcHome,
          ),
          opens: {"sidestore"},
          answer: false,
        );
        await expectLater(run(IosInstallTarget.sideStore, host),
            throwsA(isA<UpdateInstallCancelled>()));
        expect(host.confirms.single,
            allOf(contains("LiveContainer"), contains("SideStore")));
        expect(host.calls, isEmpty);
      });
    });
  });

  group("以前的更新留下的（iOS）", () {
    late Directory base;
    setUp(() => base = Directory.systemTemp.createTempSync("sl_ios_left_"));
    tearDown(() => base.deleteSync(recursive: true));

    Set<String> names(Directory dir) =>
        dir.listSync().map((e) => p.basename(e.path)).toSet();

    test("Documents/Update 和 LiveContainer 根目录：已装上的版本删掉；根目录里别的 App 的文件不动",
        () async {
      var download = Directory(p.join(base.path, "app_update"))..createSync();
      var update = Directory(p.join(base.path, "Update"))..createSync();
      var shared = Directory(p.join(base.path, "lc"))..createSync();
      const ours = [
        "simple_live_N-1.27.12-b1-aaa-ios-arm64-unsigned.ipa",
        "simple_live_N-1.27.13-b60-bbb-ios-arm64-unsigned.ipa",
        "simple_live_N-1.27.13-b61-ccc-ios-arm64-unsigned.ipa",
        "simple_live_N-1.28.0-b70-ddd-ios-arm64-unsigned.ipa",
      ];
      for (var dir in [update, shared]) {
        for (var file in ours) {
          File(p.join(dir.path, file)).writeAsStringSync("x");
        }
      }
      for (var file in [
        "Other-v1.0.0-b1-x-ios.ipa",
        "simple_live_N-1.27.12-b1-aaa-windows-x64.zip",
        "note.txt",
      ]) {
        File(p.join(shared.path, file)).writeAsStringSync("x");
      }
      await UpdateLeftovers.clean(
        downloadDir: download,
        packageDirs: [update],
        sharedDir: shared,
        version: "1.27.13",
        build: "b60-bbb",
      );
      const kept = {
        "simple_live_N-1.27.13-b61-ccc-ios-arm64-unsigned.ipa",
        "simple_live_N-1.28.0-b70-ddd-ios-arm64-unsigned.ipa",
      };
      expect(names(update), kept);
      expect(names(shared), {
        ...kept,
        "Other-v1.0.0-b1-x-ios.ipa",
        "simple_live_N-1.27.12-b1-aaa-windows-x64.zip",
        "note.txt",
      });
    });

    test("没有这些文件夹：不出错", () async {
      await UpdateLeftovers.clean(
        downloadDir: Directory(p.join(base.path, "none")),
        packageDirs: [Directory(p.join(base.path, "none2"))],
        sharedDir: Directory(p.join(base.path, "none3")),
        version: "1.27.13",
      );
      expect(base.listSync(), isEmpty);
    });
  });

  group("设置和安装来源", () {
    test("旧的设置值照样认；新增 LiveContainer、存到“文件”；不认识的按自动；只存本机", () {
      expect(SyncCompat.isLocalOnlySetting(IosInstallSetting.kKey), isTrue);
      const old = {
        "auto": IosInstallTarget.auto,
        "trollStore": IosInstallTarget.trollStore,
        "altStore": IosInstallTarget.altStore,
        "sideStore": IosInstallTarget.sideStore,
        "share": IosInstallTarget.share,
        "liveContainer": IosInstallTarget.liveContainer,
        "files": IosInstallTarget.files,
      };
      old.forEach((text, target) {
        expect(IosInstallSetting.parse(text), target, reason: text);
      });
      expect(IosInstallSetting.parse("xx"), IosInstallTarget.auto);
      expect(IosInstallSetting.parse(""), IosInstallTarget.auto);
      expect(IosInstallSetting.parse(null), IosInstallTarget.auto);
    });

    test("设置里的说明：自动不再写依次尝试", () {
      for (var target in IosInstallTarget.values) {
        expect(IosInstallTargetTile.subtitleFor(target), isNotEmpty,
            reason: target.name);
        expect(IosInstaller.targetName(target), isNotEmpty);
      }
      expect(IosInstallTargetTile.subtitleFor(IosInstallTarget.auto),
          isNot(contains("依次")));
      expect(IosInstallTargetTile.subtitleFor(IosInstallTarget.altStore),
          contains("AltStore"));
    });

    test("原生 detect 的结果", () {
      var lc = IosInstallEnv.fromMap({
        "source": "liveContainer",
        "bundleId": "com.xycz.simple-live",
        "lcHome": "/var/mobile/Containers/Data/Application/LC",
        "lcScheme": "livecontainer2",
        "lcLiveProcess": true,
        "lcShared": false,
      });
      expect(lc.source, IosInstallSource.liveContainer);
      expect(lc.lcScheme, "livecontainer2");
      expect(lc.lcLiveProcess, isTrue);
      expect(lc.toString(),
          allOf(startsWith("liveContainer"), contains("lcHome=/var/")));
      var alt = IosInstallEnv.fromMap({
        "source": "altStore",
        "bundleId": "com.xycz.simple-live.ABCDE12345",
        "altBundleId": "com.xycz.simple-live",
      });
      expect(alt.source, IosInstallSource.altStore);
      expect(alt.altBundleId, "com.xycz.simple-live");
      expect(alt.lcScheme, "livecontainer");
      expect(alt.toString(), isNot(contains("lcHome")));
      expect(IosInstallEnv.fromMap({"source": "feather"}).source,
          IosInstallSource.unknown);
      expect(IosInstallEnv.fromMap({}).source, IosInstallSource.unknown);
    });

    test("通道不可用（旧的原生代码、桌面）：按来源不明，只查一次", () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(IosInstallHost.channel, (call) async {
        calls++;
        throw MissingPluginException();
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(IosInstallHost.channel, null);
        IosInstallHost.reset();
      });
      IosInstallHost.reset();
      const host = IosInstallHost();
      expect((await host.env()).source, IosInstallSource.unknown);
      expect((await host.env()).source, IosInstallSource.unknown);
      expect(calls, 1);
    });
  });
}

/// 代替系统功能和对话框，记下做了什么
class _FakeHost extends IosInstallHost {
  _FakeHost({
    required this.docs,
    IosInstallEnv env = IosInstallEnv.unknown,
    Set<String> canOpen = const {},
    this.opens = const {},
    this.answer = true,
    this.shareFails = false,
  })  : environment = env,
        openable = canOpen;

  final String docs;
  final IosInstallEnv environment;

  /// canOpenURL 为真的 scheme
  final Set<String> openable;

  /// 打得开的 scheme
  final Set<String> opens;
  bool answer;
  final bool shareFails;

  final List<String> calls = [];
  final List<String> toasts = [];
  final List<String> excluded = [];
  final List<String> shared = [];
  final List<String> confirms = [];
  final List<IosInstallDialog> dialogs = [];

  @override
  Future<IosInstallEnv> env() async => environment;

  @override
  Future<String> documentsDir() async => docs;

  @override
  Future<String> deviceModel() async => "iPhone";

  @override
  String get appName => "Simple Live";

  @override
  Future<bool> canOpen(Uri uri) async {
    calls.add("can ${uri.scheme}");
    return openable.contains(uri.scheme);
  }

  @override
  Future<bool> open(Uri uri) async {
    calls.add("open $uri");
    return opens.contains(uri.scheme);
  }

  @override
  Future<bool> exportFile(String path) async {
    calls.add("export $path");
    return true;
  }

  @override
  Future<bool> openIn(String path) async {
    calls.add("openIn $path");
    return false;
  }

  @override
  Future<bool> excludeFromBackup(String path) async {
    excluded.add(path);
    return true;
  }

  @override
  Future<void> share(String path) async {
    if (shareFails) {
      throw Exception("share failed");
    }
    shared.add(path);
  }

  @override
  Future<bool> confirm(String text) async {
    confirms.add(text);
    return answer;
  }

  @override
  Future<void> showDialog(IosInstallDialog dialog) async => dialogs.add(dialog);

  @override
  void toast(String text) => toasts.add(text);
}
