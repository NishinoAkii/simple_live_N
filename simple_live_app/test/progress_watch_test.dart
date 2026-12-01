import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/player/progress_watch.dart';
import 'package:simple_live_core/simple_live_core.dart';

import 'fakes/fake_player.dart';
import 'fakes/memory_storage.dart';

// 播放时间看门狗：在播、时间却一直不走（画面停住了）就重新连接，不管 mpv 有没有报缓冲

class _TestSettings extends AppSettingsController {
  @override
  // ignore: must_call_super
  void onInit() {}
}

/// 直播间：只记下要不要重连，不真的去读播放地址
class _Room extends LiveRoomController {
  _Room()
      : super(
          pSite: Site(id: "test", liveSite: LiveSite(), logo: "", name: "测试"),
          pRoomId: "1",
        );

  @override
  // ignore: overridden_fields
  final Player player = FakePlayer();

  final reasons = <String>[];

  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  // ignore: must_call_super
  void onClose() {}

  @override
  Future<void> recoverPlayback(String reason) async => reasons.add(reason);

  @override
  void loadData() {}

  @override
  Future<void> openPlaylist({int startIndex = 0}) async {}
}

void main() {
  group("ProgressWatch", () {
    var t0 = DateTime(2026, 11, 30, 15, 40);
    DateTime at(int seconds) => t0.add(Duration(seconds: seconds));
    Duration pos(int seconds) => Duration(seconds: seconds);

    test("时间在走：不算卡住", () {
      var watch = ProgressWatch();
      for (var s = 0; s <= 120; s += 5) {
        expect(
          watch.check(position: pos(s), active: true, buffering: false, now: at(s)),
          isFalse,
        );
      }
    });

    test("没在缓冲、20 秒没走：卡住了；报一次以后重新算", () {
      var watch = ProgressWatch();
      bool check(int s) =>
          watch.check(position: pos(7), active: true, buffering: false, now: at(s));
      expect(check(0), isFalse);
      expect(check(15), isFalse);
      expect(watch.stalledFor(at(15)), const Duration(seconds: 15));
      expect(check(20), isTrue);
      expect(check(25), isFalse);
      expect(check(40), isTrue);
    });

    test("在缓冲：等到 75 秒（网络慢时缓冲的看门狗会多等）", () {
      var watch = ProgressWatch();
      bool check(int s) =>
          watch.check(position: pos(7), active: true, buffering: true, now: at(s));
      expect(check(0), isFalse);
      expect(check(60), isFalse);
      expect(check(74), isFalse);
      expect(check(75), isTrue);
    });

    test("暂停、重连、没在播的时候不算，回来以后从头算", () {
      var watch = ProgressWatch();
      expect(
        watch.check(position: pos(7), active: true, buffering: false, now: at(0)),
        isFalse,
      );
      expect(
        watch.check(position: pos(7), active: false, buffering: false, now: at(30)),
        isFalse,
      );
      expect(
        watch.check(position: pos(7), active: true, buffering: false, now: at(35)),
        isFalse,
      );
      expect(
        watch.check(position: pos(7), active: true, buffering: false, now: at(50)),
        isFalse,
      );
      expect(
        watch.check(position: pos(7), active: true, buffering: false, now: at(55)),
        isTrue,
      );
      watch.reset();
      expect(watch.stalledFor(at(60)), Duration.zero);
    });
  });

  group("直播间", () {
    late _Room room;
    FakePlayer fake() => room.player as FakePlayer;
    var t0 = DateTime(2026, 11, 30, 15, 40);
    DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

    setUp(() {
      Get.testMode = true;
      MemoryStorage.install();
      Get.put<AppSettingsController>(_TestSettings());
      room = Get.put<LiveRoomController>(_Room()) as _Room;
      room.liveStatus.value = true;
      room.detail.value = LiveRoomDetail(
        roomId: "1",
        title: "t",
        cover: "",
        userName: "u",
        userAvatar: "",
        online: 0,
        status: true,
        url: "",
      );
      fake().current = const PlayerState(
        playing: true,
        position: Duration(seconds: 7),
      );
      room.qualites.value = [LivePlayQuality(quality: "原画", data: 1)];
      room.currentQuality = 0;
    });
    tearDown(() {
      room.chatLog.dispose();
      Get.reset();
    });

    test("画面停住 20 秒（没报缓冲）：重新连接", () {
      room.checkProgress(now: at(0));
      room.checkProgress(now: at(10));
      expect(room.reasons, isEmpty);
      room.checkProgress(now: at(20));
      expect(room.reasons, ["卡住太久"]);
    });

    test("时间在走、用户暂停、已下播：不重连", () {
      for (var s = 0; s <= 40; s += 5) {
        fake().current = fake().current.copyWith(position: Duration(seconds: s));
        room.checkProgress(now: at(s));
      }
      expect(room.reasons, isEmpty);
      room.livePause.paused.value = true;
      for (var s = 45; s <= 90; s += 5) {
        room.checkProgress(now: at(s));
      }
      expect(room.reasons, isEmpty);
      room.livePause.paused.value = false;
      room.liveStatus.value = false;
      for (var s = 95; s <= 140; s += 5) {
        room.checkProgress(now: at(s));
      }
      expect(room.reasons, isEmpty);
    });

    test("重连已经放弃（等手动刷新）、没有清晰度时不报", () {
      void run(int from) {
        for (var s = from; s <= from + 60; s += 5) {
          room.checkProgress(now: at(s));
        }
      }

      room.recoverAttempts = LiveRoomController.kMaxRecoverAttempts;
      run(0);
      expect(room.reasons, isEmpty);
      room.recoverAttempts = 0;
      room.qualites.clear();
      run(100);
      expect(room.reasons, isEmpty);
      room.qualites.value = [LivePlayQuality(quality: "原画", data: 1)];
      room.currentQuality = -1;
      run(200);
      expect(room.reasons, isEmpty);
      room.currentQuality = 0;
      room.checkProgress(now: at(300));
      room.checkProgress(now: at(320));
      expect(room.reasons, ["卡住太久"]);
    });

    test("手动刷新以后、新的播放列表打开之前不看（画面还是原来的）", () {
      room.refreshRoom();
      for (var s = 0; s <= 60; s += 5) {
        room.checkProgress(now: at(s));
      }
      expect(room.reasons, isEmpty);
      room.initPlaylist();
      room.checkProgress(now: at(65));
      room.checkProgress(now: at(85));
      expect(room.reasons, ["卡住太久"]);
    });

    test("mpv 说没在播（停了）不算", () {
      fake().current = fake().current.copyWith(playing: false);
      for (var s = 0; s <= 60; s += 5) {
        room.checkProgress(now: at(s));
      }
      expect(room.reasons, isEmpty);
    });

    test("每段都报的 MOOV 警告只记第一次，别的照常记", () {
      const moov = "mov,mp4,m4a,3gp,3g2,mj2: Found duplicated MOOV Atom. Skipped it";
      expect(room.shouldLogPlayerLine(moov), isTrue);
      expect(room.shouldLogPlayerLine(moov), isFalse);
      expect(room.shouldLogPlayerLine(moov), isFalse);
      expect(room.shouldLogPlayerLine("Failed to open segment"), isTrue);
      expect(room.shouldLogPlayerLine("Failed to open segment"), isTrue);
    });
  });
}
