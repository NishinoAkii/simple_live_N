import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive/hive.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_core/simple_live_core.dart';

// “调试模式”：核心库的日志（取流、请求）马上跟着开关，不用等下次启动。
// 正式版里关着时不记，调试版一直记

void main() {
  late Directory temp;
  late LocalStorageService storage;
  late bool before;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Get.testMode = true;
    before = CoreLog.enableLog;
    temp = await Directory.systemTemp.createTemp('debug_log_switch');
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
    CoreLog.enableLog = before;
    Get.reset();
    await Hive.close();
    await temp.delete(recursive: true);
  });

  test("正式版：跟着开关；调试版一直开着", () {
    expect(AppSettingsController.coreLogOn(false, release: true), isFalse);
    expect(AppSettingsController.coreLogOn(true, release: true), isTrue);
    expect(AppSettingsController.coreLogOn(false, release: false), isTrue);
    expect(AppSettingsController.coreLogOn(true, release: false), isTrue);
  });

  test("打开调试模式：核心库的日志马上打开，设置也存下", () {
    var settings = Get.put(AppSettingsController());
    CoreLog.enableLog = false;
    settings.setLogEnable(true);
    expect(CoreLog.enableLog, isTrue);
    expect(settings.logEnable.value, isTrue);
    expect(storage.getValue(LocalStorageService.kLogEnable, false), isTrue);
  });
}
