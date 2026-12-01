// 设置“播放时使用登录账号”：默认开，启动时（打开直播间之前）和每次修改时写入
// PlayLogin.enabled，单独的键保存。
//   flutter test --no-pub test/play_login_setting_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_tv_app/modules/settings/settings_controller.dart';
import 'package:simple_live_tv_app/modules/settings/settings_page.dart';
import 'package:simple_live_tv_app/services/local_storage_service.dart';
import 'package:simple_live_tv_app/widgets/settings_item_widget.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;

  Future<void> start() async {
    tmp = Directory.systemTemp.createTempSync("tv_play_login_");
    Hive.init(tmp.path);
    await Get.put(LocalStorageService()).init();
  }

  Future<void> stop() async {
    PlayLogin.enabled = true;
    Get.reset();
    await Hive.close();
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  }

  tearDown(() async {
    // 改过开关的测试都恢复默认
    PlayLogin.enabled = true;
  });

  bool stored() => LocalStorageService.instance
      .getValue(LocalStorageService.kPlayWithLogin, true);

  test("默认开：启动时写入 true", () async {
    await start();
    PlayLogin.enabled = false;
    Get.put(AppSettingsController());
    expect(AppSettingsController.instance.playWithLogin.value, isTrue);
    expect(PlayLogin.enabled, isTrue);
    await stop();
  });

  test("保存的是关：启动时写入 false", () async {
    await start();
    await LocalStorageService.instance
        .setValue(LocalStorageService.kPlayWithLogin, false);
    Get.put(AppSettingsController());
    expect(AppSettingsController.instance.playWithLogin.value, isFalse);
    expect(PlayLogin.enabled, isFalse);
    await stop();
  });

  test("修改时立即写入并保存，重启后不变", () async {
    await start();
    Get.put(AppSettingsController());
    AppSettingsController.instance.setPlayWithLogin(false);
    expect(PlayLogin.enabled, isFalse);
    expect(stored(), isFalse);
    // 模拟重启
    PlayLogin.enabled = true;
    Get.delete<AppSettingsController>();
    Get.put(AppSettingsController());
    expect(PlayLogin.enabled, isFalse);
    AppSettingsController.instance.setPlayWithLogin(true);
    expect(PlayLogin.enabled, isTrue);
    expect(stored(), isTrue);
    // 用自己的键，不碰别的设置
    expect(
      LocalStorageService.instance
          .getValue(LocalStorageService.kQualityLevel, 1),
      1,
    );
    await stop();
  });

  testWidgets("设置页“播放”里的一行：标题、说明，切换后写入开关", (tester) async {
    // 界面测试里用内存存储（Hive 的写入在假时钟里等不到完成）
    var memory = _MemoryStorage();
    await tester.runAsync(() async {
      tmp = Directory.systemTemp.createTempSync("tv_play_login_");
      Hive.init(tmp.path);
      // 屏蔽词只读不写
      memory.shieldBox = await Hive.openBox<String>("TVDanmuShield");
    });
    Get.put<LocalStorageService>(memory);
    addTearDown(() {
      PlayLogin.enabled = true;
      Get.reset();
    });
    Get.put(AppSettingsController());
    Get.put(SettingsController());
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(1920, 1080),
        builder: (_, __) => GetMaterialApp(
          home: Scaffold(
            body: const SettingsPage().buildPlayerSettings(),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text("播放时使用登录账号"), findsOneWidget);
    expect(
      find.text("开启时按登录账号获取清晰度和播放地址，可观看需登录的清晰度。关闭后按游客获取，弹幕仍使用登录账号"),
      findsOneWidget,
    );
    var row = find.ancestor(
      of: find.text("播放时使用登录账号"),
      matching: find.byType(SettingsItemWidget),
    );
    expect(tester.widget<SettingsItemWidget>(row).value, 1);
    tester.widget<SettingsItemWidget>(row).onChanged(0);
    await tester.pump();
    expect(PlayLogin.enabled, isFalse);
    expect(tester.widget<SettingsItemWidget>(row).value, 0);
    expect(
      find.descendant(of: row, matching: find.text("关")),
      findsOneWidget,
    );
    expect(memory.values[LocalStorageService.kPlayWithLogin], isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await Hive.close();
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
  }, timeout: const Timeout(Duration(seconds: 60)));
}

/// 内存里的设置存储（只给界面测试用）
class _MemoryStorage extends LocalStorageService {
  final values = <dynamic, dynamic>{};

  @override
  Future<void> init() async {}

  @override
  T getValue<T>(dynamic key, T defaultValue) =>
      values.containsKey(key) ? values[key] as T : defaultValue;

  @override
  Future setValue<T>(dynamic key, T value) async {
    values[key] = value;
  }
}
