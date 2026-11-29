import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/player_drag_adjust.dart';
import 'package:simple_live_app/app/player_mute.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/listen_mode.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/player/player_controls.dart';
import 'package:simple_live_app/services/background_playback.dart';
import 'package:simple_live_app/services/local_storage_service.dart';
import 'package:simple_live_app/services/sync_compat.dart';
import 'package:simple_live_core/simple_live_core.dart';

import 'fakes/fake_player.dart';
import 'fakes/memory_storage.dart';

// 手机上的声音：播放器自己的音量一直开满（音量由系统管），别的设备同步过来的音量
// 不会让它没声音；底栏的声音按钮只管静音；播放器音量不在设备之间同步

class _TestSettings extends AppSettingsController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

class _Room extends LiveRoomController {
  _Room()
      : super(
          pSite: Site(id: "test", liveSite: LiveSite(), logo: "", name: "测试"),
          pRoomId: "1",
        );

  @override
  // ignore: overridden_fields
  final Player player = FakePlayer();

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}
}

void main() {
  late AppSettingsController settings;
  late _Room room;
  FakePlayer fake() => room.player as FakePlayer;

  setUp(() {
    Get.testMode = true;
    MemoryStorage.install();
    settings = Get.put<AppSettingsController>(_TestSettings());
    // 电脑上调成了 0，又同步到了手机
    settings.playerVolume.value = 0;
    room = Get.put<LiveRoomController>(_Room()) as _Room;
  });
  tearDown(() {
    PlayerDragAdjust.debugMobile = null;
    room.chatLog.dispose();
    Get.reset();
  });

  group("播放器自己的音量", () {
    test("手机上一直开满；电脑上是设置里的", () {
      PlayerDragAdjust.debugMobile = true;
      expect(PlayerMute.outputVolume, 100);
      PlayerDragAdjust.debugMobile = false;
      expect(PlayerMute.outputVolume, 0);
      settings.playerVolume.value = 35;
      expect(PlayerMute.outputVolume, 35);
    });

    test("手机：静音是 0，取消静音开满，不看同步过来的音量", () {
      PlayerDragAdjust.debugMobile = true;
      room.setMuted(true);
      expect(fake().volume, 0);
      room.setMuted(false);
      expect(fake().volume, 100);
      expect(room.muted.value, isFalse);
      // 设置里的音量没被改掉
      expect(settings.playerVolume.value, 0);
    });

    test("电脑：取消静音回到设置里的音量", () {
      PlayerDragAdjust.debugMobile = false;
      settings.playerVolume.value = 40;
      room.setMuted(true);
      expect(fake().volume, 0);
      room.setMuted(false);
      expect(fake().volume, 40);
    });

    test("静音时调大系统音量取消静音；第一次读到的、调小的不算", () {
      PlayerDragAdjust.debugMobile = true;
      room.setMuted(true);
      room.onSystemVolume(0.5);
      expect(room.muted.value, isTrue);
      room.onSystemVolume(0.3);
      expect(room.muted.value, isTrue);
      room.onSystemVolume(0.4);
      expect(room.muted.value, isFalse);
      expect(fake().volume, 100);
      // 没静音时调音量什么都不动
      fake().volume = null;
      room.onSystemVolume(0.6);
      expect(fake().volume, isNull);
      expect(PlayerMute.unmutesOnSystemVolume(null, 1), isFalse);
      expect(PlayerMute.unmutesOnSystemVolume(0.2, 0.2), isFalse);
    });

    test("别的应用出声压低音量、恢复：按手机的开满算，静音时一直是 0", () {
      PlayerDragAdjust.debugMobile = true;
      room.livePause.playing.value = true;
      room.onAudioFocus(AudioFocusEvent.duck);
      expect(fake().volume, closeTo(100 * AudioFocusPolicy.duckVolume, 1e-9));
      room.onAudioFocus(AudioFocusEvent.gain);
      expect(fake().volume, 100);
      room.setMuted(true);
      room.onAudioFocus(AudioFocusEvent.duck);
      expect(fake().volume, 0);
      room.onAudioFocus(AudioFocusEvent.gain);
      expect(fake().volume, 0);
    });

    test("快捷键的静音也按这个音量", () {
      PlayerDragAdjust.debugMobile = true;
      var player = FakePlayer();
      expect(PlayerMute.toggle(player), isTrue);
      expect(player.volume, 0);
      expect(PlayerMute.toggle(player), isFalse);
      expect(player.volume, 100);
    });
  });

  group("底栏的声音按钮", () {
    Future<void> pump(WidgetTester tester) => tester.pumpWidget(GetMaterialApp(
          navigatorObservers: [FlutterSmartDialog.observer],
          builder: FlutterSmartDialog.init(),
          home: Scaffold(
            backgroundColor: Colors.black,
            body: Center(child: buildVolumeButton(room, GlobalKey())),
          ),
        ));

    testWidgets("手机：点一下静音，再点取消静音", (tester) async {
      PlayerDragAdjust.debugMobile = true;
      await pump(tester);
      expect(find.byIcon(Icons.volume_up), findsOneWidget);
      expect(tester.widget<IconButton>(find.byType(IconButton)).tooltip, "静音");
      await tester.tap(find.byType(IconButton));
      await tester.pump();
      expect(room.muted.value, isTrue);
      expect(fake().volume, 0);
      expect(find.byIcon(Icons.volume_off), findsOneWidget);
      expect(
        tester.widget<IconButton>(find.byType(IconButton)).tooltip,
        "取消静音",
      );
      await tester.tap(find.byType(IconButton));
      await tester.pump();
      expect(room.muted.value, isFalse);
      expect(fake().volume, 100);
    });

    testWidgets("电脑：和原来一样，图标是小音量，点了不切换静音", (tester) async {
      PlayerDragAdjust.debugMobile = false;
      await pump(tester);
      expect(find.byIcon(Icons.volume_down), findsOneWidget);
      expect(tester.widget<IconButton>(find.byType(IconButton)).tooltip, isNull);
      await tester.tap(find.byType(IconButton));
      // 音量条一直在动画，不等它停
      await tester.pump(const Duration(milliseconds: 500));
      expect(room.muted.value, isFalse);
      // 点开的是音量条
      expect(find.byType(Slider), findsOneWidget);
      unawaited(SmartDialog.dismiss());
      await tester.pump(const Duration(milliseconds: 500));
      room.muted.value = true;
      await tester.pump();
      expect(find.byIcon(Icons.volume_off), findsOneWidget);
    });
  });

  test("播放器音量只在本机：不进备份，恢复时留本机的", () {
    expect(SyncCompat.isLocalOnlySetting(LocalStorageService.kPlayerVolume),
        isTrue);
    var merged = SyncCompat.mergeRestoredSettings(
      {LocalStorageService.kPlayerVolume: 80.0},
      {LocalStorageService.kPlayerVolume: 0.0, "PlayerScaleMode": 1},
      const {},
    );
    expect(merged[LocalStorageService.kPlayerVolume], 80.0);
    expect(merged["PlayerScaleMode"], 1);
  });
}
