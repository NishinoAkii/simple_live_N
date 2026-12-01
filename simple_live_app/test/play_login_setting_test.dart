import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/sync_compat.dart';
import 'package:simple_live_core/simple_live_core.dart';

// 设置里的“播放时使用登录账号”：默认开；改了以后写进核心库的 PlayLogin 和本地存储，
// 下次启动照存着的来

void main() {
  late Directory temp;
  late LocalStorageService storage;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Get.testMode = true;
    PlayLogin.enabled = true;
    temp = await Directory.systemTemp.createTemp('play_login_setting');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => temp.path,
    );
    Hive.init(temp.path);
    storage = Get.put(LocalStorageService());
    await storage.init();
  });

  tearDown(() async {
    PlayLogin.enabled = true;
    Get.reset();
    await Hive.close();
    await temp.delete(recursive: true);
  });

  test("默认带登录取清晰度和播放地址", () {
    var settings = Get.put(AppSettingsController());
    expect(settings.playWithLogin.value, isTrue);
    expect(PlayLogin.enabled, isTrue);
  });

  test("关掉：马上写进核心库和本地存储；再打开也一样", () {
    var settings = Get.put(AppSettingsController());
    settings.setPlayWithLogin(false);
    expect(settings.playWithLogin.value, isFalse);
    expect(PlayLogin.enabled, isFalse);
    expect(storage.getValue(LocalStorageService.kPlayWithLogin, true), isFalse);
    settings.setPlayWithLogin(true);
    expect(settings.playWithLogin.value, isTrue);
    expect(PlayLogin.enabled, isTrue);
    expect(storage.getValue(LocalStorageService.kPlayWithLogin, false), isTrue);
  });

  test("下次启动（副窗口也是）：照存着的写进核心库", () async {
    await storage.setValue(LocalStorageService.kPlayWithLogin, false);
    var settings = Get.put(AppSettingsController());
    expect(settings.playWithLogin.value, isFalse);
    expect(PlayLogin.enabled, isFalse);
  });

  test("是本版本才有的设置：备份时放在扩展部分，恢复官方版的备份时保留本机的", () {
    expect(SyncCompat.isExtSetting(LocalStorageService.kPlayWithLogin), isTrue);
    var merged = SyncCompat.mergeRestoredSettings(
      {LocalStorageService.kPlayWithLogin: false},
      <String, dynamic>{},
      null,
    );
    expect(merged[LocalStorageService.kPlayWithLogin], isFalse);
  });

  test("存着的是开：核心库里上次关着的也改回来", () async {
    PlayLogin.enabled = false;
    await storage.setValue(LocalStorageService.kPlayWithLogin, true);
    Get.put(AppSettingsController());
    expect(PlayLogin.enabled, isTrue);
  });
}
