import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/player_drag_adjust.dart';
import 'package:simple_live_app/app/player_mute.dart';
import 'package:simple_live_app/app/volume_boost.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/sync_compat.dart';

import 'fakes/memory_storage.dart';

// 音量增强：上限 100/150/200/300；电脑上音量条、快捷键调到上限；
// 手机上 100% 以内是系统音量，以上是播放器增益

class _TestSettings extends AppSettingsController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

void main() {
  late AppSettingsController settings;

  setUp(() {
    Get.testMode = true;
    MemoryStorage.install();
    settings = Get.put<AppSettingsController>(_TestSettings());
    VolumeBoost.phoneGain = 100;
  });
  tearDown(() {
    PlayerDragAdjust.debugMobile = null;
    VolumeBoost.phoneGain = 100;
    Get.reset();
  });

  test("默认关闭：上限 100%，存的不是选项时也当关闭", () {
    expect(VolumeBoost.max, 100);
    settings.volumeBoost.value = 175;
    expect(VolumeBoost.max, 100);
    settings.setVolumeBoost(200);
    expect(VolumeBoost.max, 200);
    expect(
      LocalStorageService.instance
          .getValue(LocalStorageService.kPlayerVolumeBoost, 100),
      200,
    );
  });

  test("快捷键、滚轮每次 ±5，到上限为止", () {
    expect(PlayerMute.step(98, 5), 100);
    settings.setVolumeBoost(150);
    expect(PlayerMute.step(98, 5), 103);
    expect(PlayerMute.step(148, 5), 150);
    expect(PlayerMute.step(3, -5), 0);
    expect(VolumeBoost.clamp(260), 150);
  });

  test("竖滑范围跟着上限", () {
    double value(double y, {double max = 1.0}) => PlayerDragAdjust.dragValue(
          start: 1.0,
          startY: 100,
          y: y,
          range: 100,
          max: max,
        );
    expect(value(0), 1.0);
    settings.setVolumeBoost(300);
    expect(VolumeBoost.dragMax, 3.0);
    expect(value(0, max: VolumeBoost.dragMax), 2.0);
    expect(value(-500, max: VolumeBoost.dragMax), 3.0);
    expect(PlayerDragAdjust.volumePercent(2.0), 200);
  });

  group("手机", () {
    setUp(() => PlayerDragAdjust.debugMobile = true);

    test("100% 以内调系统音量，增益是 100%；以上系统音量开满", () {
      var low = VolumeBoost.phoneSplit(60);
      expect(low.system, 0.6);
      expect(low.gain, 100);
      var full = VolumeBoost.phoneSplit(100);
      expect(full.system, 1);
      expect(full.gain, 100);
      var high = VolumeBoost.phoneSplit(185);
      expect(high.system, 1);
      expect(high.gain, 185);
    });

    test("起点：系统音量没开满时是系统音量，开满时算上增益", () {
      settings.setVolumeBoost(200);
      VolumeBoost.phoneGain = 150;
      expect(VolumeBoost.phoneStart(0.4), 0.4);
      expect(VolumeBoost.phoneStart(1.0), 1.5);
    });

    test("播放器音量是增益；关了增强时一直 100%", () {
      expect(PlayerMute.outputVolume, 100);
      VolumeBoost.phoneGain = 180;
      expect(PlayerMute.outputVolume, 100);
      settings.setVolumeBoost(200);
      expect(PlayerMute.outputVolume, 180);
      settings.setVolumeBoost(150);
      expect(PlayerMute.outputVolume, 150);
    });
  });

  test("调低上限：记的音量、增益降到新上限", () async {
    settings.setVolumeBoost(300);
    settings.setPlayerVolume(250);
    VolumeBoost.phoneGain = 280;
    settings.setVolumeBoost(150);
    await VolumeBoost.changed();
    expect(settings.playerVolume.value, 150);
    expect(VolumeBoost.phoneGain, 150);
    settings.setVolumeBoost(100);
    await VolumeBoost.changed();
    expect(settings.playerVolume.value, 100);
  });

  test("只在本机，不同步", () {
    expect(
      SyncCompat.localOnlySettingKeys,
      contains(LocalStorageService.kPlayerVolumeBoost),
    );
  });
}
