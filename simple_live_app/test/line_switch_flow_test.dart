import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/play_prefs.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/live_room_playback.dart';
import 'package:simple_live_core/simple_live_core.dart';

import 'fakes/fake_player.dart';

// 无缝换线路：一条线路打不开（mpv 报“Failed to open <地址>.”）时直接换下一条，
// 不出“正在重新连接（n/8）”；播起来以后断的照原来重连；
// 断流重连从上次播起来的那条开始，打不开过的排在最后

/// 不读本地存储的设置
class _TestSettings extends AppSettingsController {
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  void enterRoomContext(RoomContext context) {}
}

/// 每一档三条线路；地址带着每次取都不一样的签名
class _Site extends LiveSite {
  int fetches = 0;

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    return LiveRoomDetail(
      roomId: roomId,
      title: "标题",
      cover: "",
      userName: "主播",
      userAvatar: "",
      online: 0,
      status: true,
      url: "",
    );
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites(
      {required LiveRoomDetail detail}) async {
    return [
      for (var name in const ["原画", "高清"])
        LivePlayQuality(quality: name, data: name),
    ];
  }

  @override
  Future<LivePlayUrl> getPlayUrls(
      {required LiveRoomDetail detail, required LivePlayQuality quality}) async {
    var t = ++fetches;
    return LivePlayUrl(urls: [
      for (var host in const ["a", "b", "c"])
        "https://$host.example/${quality.quality}.flv?t=$t",
    ]);
  }
}

/// 不加载 mpv：跳到哪条记下来，不设网络参数
class _LinePlayer extends FakePlayer {
  final jumps = <int>[];

  @override
  PlatformPlayer? get platform => null;

  @override
  Future<void> jump(int index) async {
    jumps.add(index);
  }
}

/// 直播间：打开播放列表时只记下从哪条开始，交给播放器的地址就是取到的地址
class _Room extends LiveRoomController {
  _Room(this.fake)
      : super(
          pSite: Site(id: "test", liveSite: fake, logo: "", name: "测试"),
          pRoomId: "1",
        ) {
    toast = (_) {};
  }
  final _Site fake;

  /// 每次打开播放列表时从第几条开始
  final opened = <int>[];
  final sys = <String>[];
  final recovers = <String>[];

  /// 为 true 时断流重连只记下来，不真的去连
  bool stubRecover = true;

  @override
  // ignore: overridden_fields
  final Player player = _LinePlayer();

  _LinePlayer get linePlayer => player as _LinePlayer;

  @override
  Future<void> openPlaylist({int startIndex = 0}) async {
    opened.add(startIndex);
    currentLineInfo.value = "线路${startIndex + 1}";
    startLineRound(List.of(playUrls), startIndex);
    linePlayer.setPlaying(true);
  }

  @override
  void addSysMsg(String msg) => sys.add(msg);

  @override
  void loadData() {}

  @override
  Future<void> recoverPlayback(String reason) async {
    if (stubRecover) {
      recovers.add(reason);
      return;
    }
    await super.recoverPlayback(reason);
  }

  /// 已经打开第 [quality] 档，从第一条线路开始
  Future<void> startPlaying({int quality = 0}) async {
    detail.value = await fake.getRoomDetail(roomId: "1");
    liveStatus.value = true;
    qualites.value = await fake.getPlayQualites(detail: detail.value!);
    expect(await openQuality(quality), isTrue);
    await settle();
    opened.clear();
  }

  /// mpv 报第 [line] 条线路打不开
  void openFailed(int line) => mediaError("Failed to open ${playUrls[line]}.");

  /// 现在这条播起来了（media_kit 先报“在缓冲”，播起来以后报“没在缓冲”）
  void plays() {
    noteLineBuffering(true);
    noteLineBuffering(false);
  }
}

Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

const _tcp = "tcp: Connection to tcp://a.example:443 failed: Error number -138 occurred";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Site fake;
  late _Room room;

  // 播放出错时会关掉屏幕常亮：测试里没有这个插件，回一个空结果
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler(
    "dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle",
    (_) async => const StandardMessageCodec().encodeMessage(<Object?>[null]),
  );

  setUp(() {
    Get.testMode = true;
    Get.put<AppSettingsController>(_TestSettings());
    PlayPrefs.instance = PlayPrefs.forTest();
    fake = _Site();
    room = _Room(fake);
    room.initLivePause();
  });
  tearDown(() {
    room.livePause.dispose();
    room.disposePlaybackWatchdog();
    PlayPrefs.instance = null;
    Get.reset();
  });

  group("打不开就换下一条", () {
    test("第一条打不开：不重连，换到第二条（mpv 自己接着播）；播起来以后聊天区说一句", () async {
      await room.startPlaying();
      room.openFailed(0);
      expect(room.recovers, isEmpty);
      expect(room.currentLineIndex, 1);
      expect(room.currentLineInfo.value, "线路2");
      // mpv 已经在播下一条：不再跳一次（同一条不打开两次）
      expect(room.linePlayer.jumps, isEmpty);
      expect(room.sys, isEmpty);
      room.plays();
      expect(room.sys, ["线路1 无法播放，已换到线路2"]);
      expect(room.lineMemory.lastPlayed, 1);
      expect(room.lineMemory.bad, {0});
      // 之后再卡、再好：不再说
      room.plays();
      expect(room.sys, hasLength(1));
    });

    test("连着两条打不开：说一句，列出两条", () async {
      await room.startPlaying();
      room.openFailed(0);
      room.openFailed(1);
      expect(room.currentLineIndex, 2);
      room.plays();
      expect(room.sys, ["线路1、2 无法播放，已换到线路3"]);
      expect(room.recovers, isEmpty);
    });

    test("最后一条打不开：跳回前面还没试过的；都打不开时照原来重连", () async {
      await room.startPlaying();
      room.changePlayLine(2);
      await settle();
      expect(room.linePlayer.jumps, [2]);
      room.openFailed(2);
      await settle();
      expect(room.currentLineIndex, 0);
      expect(room.linePlayer.jumps, [2, 0]);
      room.openFailed(0);
      await settle();
      expect(room.currentLineIndex, 1);
      expect(room.linePlayer.jumps, [2, 0]);
      expect(room.recovers, isEmpty);
      room.openFailed(1);
      await settle();
      expect(room.recovers, ["播放出错"]);
      expect(room.lineMemory.bad, {0, 1, 2});
    });

    test("同一条报两次：只换一次", () async {
      await room.startPlaying();
      room.openFailed(0);
      room.openFailed(0);
      expect(room.currentLineIndex, 1);
      expect(room.recovers, isEmpty);
    });

    test("连不上时先报 tcp 的错：等 mpv 报打不开再换，不重连", () async {
      await room.startPlaying();
      room.mediaError(_tcp);
      expect(room.recovers, isEmpty);
      expect(room.currentLineIndex, 0);
      room.openFailed(0);
      expect(room.currentLineIndex, 1);
      await Future<void>.delayed(
          LiveRoomController.kLineVerdictWait + const Duration(milliseconds: 200));
      expect(room.recovers, isEmpty);
    });

    test("还没播起来时报了别的错、一直没报打不开：等一下以后照原来重连", () async {
      await room.startPlaying();
      room.mediaError(_tcp);
      room.mediaError(_tcp);
      expect(room.recovers, isEmpty);
      await Future<void>.delayed(
          LiveRoomController.kLineVerdictWait + const Duration(milliseconds: 200));
      expect(room.recovers, ["播放出错"]);
      expect(room.currentLineIndex, 0);
    });
  });

  group("照原来重连的情况", () {
    test("播起来以后断的：马上重连，不换线路", () async {
      await room.startPlaying();
      room.plays();
      room.mediaError(_tcp);
      expect(room.recovers, ["播放出错"]);
      room.openFailed(1);
      expect(room.recovers, ["播放出错", "播放出错"]);
      expect(room.currentLineIndex, 0);
      expect(room.lineMemory.bad, isEmpty);
    });

    test("只有一条线路（YouTube 的合成地址等）：打不开就重连", () async {
      await room.startPlaying();
      room.playUrls.value = [room.playUrls.first];
      await room.openPlaylist();
      room.openFailed(0);
      expect(room.recovers, ["播放出错"]);
    });

    test("报的不是这个列表里的地址（原来那个列表的）：照原来重连", () async {
      await room.startPlaying();
      room.mediaError("Failed to open https://old.example/x.flv?t=0.");
      expect(room.recovers, ["播放出错"]);
      expect(room.currentLineIndex, 0);
    });

    test("暂停着：不换线路", () async {
      await room.startPlaying();
      await room.pauseLive();
      room.openFailed(0);
      expect(room.currentLineIndex, 0);
      // 交给断流重连，它在暂停时什么都不做
      expect(room.recovers, ["播放出错"]);
    });

    test("正在断流重连（等着重新取地址）：旧列表打不开不换线路", () async {
      await room.startPlaying();
      room.stubRecover = false;
      room.linePlayer.setPlaying(false);
      var recovering = room.recoverPlayback("直播断流了");
      await settle();
      expect(room.recovering, isTrue);
      room.openFailed(0);
      expect(room.currentLineIndex, 0);
      await recovering;
      expect(room.opened, [0]);
      expect(room.recovering, isFalse);
    });
  });

  group("断流重连选线路", () {
    test("从上次播起来的那条开始，打不开过的排在最后", () async {
      await room.startPlaying();
      room.openFailed(0);
      room.plays();
      // 第二条播了一阵断了：重新取地址，还从第二条开始（原来是回到第一条）
      room.stubRecover = false;
      room.linePlayer.setPlaying(false);
      await room.recoverPlayback("直播断流了");
      expect(room.opened, [1]);
      expect(room.currentLineIndex, 1);
      // 又断了（还没播稳）：第二次从第三条，打不开过的第一条最后
      await room.recoverPlayback("直播断流了");
      expect(room.opened, [1, 2]);
      await room.recoverPlayback("直播断流了");
      expect(room.opened, [1, 2, 0]);
    });

    test("重连打开的那条又打不开：接着无缝换，不再多等一轮", () async {
      await room.startPlaying();
      room.openFailed(0);
      room.plays();
      room.stubRecover = false;
      room.linePlayer.setPlaying(false);
      await room.recoverPlayback("直播断流了");
      expect(room.opened, [1]);
      room.openFailed(1);
      expect(room.currentLineIndex, 2);
      expect(room.recovering, isFalse);
      room.plays();
      expect(room.sys.last, "线路2 无法播放，已换到线路3");
      expect(room.lineMemory.lastPlayed, 2);
      expect(room.lineMemory.bad, {0, 1});
    });

    test("继续播放（暂停以后）照记下的线路：从播起来的那条开始，不忘", () async {
      await room.startPlaying();
      room.openFailed(0);
      room.plays();
      await room.pauseLive();
      await room.resumeLive();
      expect(room.opened, [1]);
      expect(room.lineMemory.bad, {0});
    });
  });

  group("什么时候忘掉", () {
    Future<void> learn() async {
      room.openFailed(0);
      room.plays();
      expect(room.lineMemory.bad, {0});
    }

    test("手动换线路忘掉；花屏时自动换线路不忘", () async {
      await room.startPlaying();
      await learn();
      room.changePlayLine(2, manual: false);
      expect(room.lineMemory.bad, {0});
      room.changePlayLine(2);
      expect(room.lineMemory.bad, isEmpty);
      expect(room.lineMemory.lastPlayed, isNull);
    });

    test("自己换清晰度忘掉（换回同一档也是）", () async {
      await room.startPlaying();
      await learn();
      await room.switchQualityManually(0);
      expect(room.lineMemory.bad, isEmpty);
      expect(room.currentLineIndex, 0);
    });

    test("手动刷新、换直播间忘掉", () async {
      await room.startPlaying();
      await learn();
      room.refreshRoom();
      expect(room.lineMemory.bad, isEmpty);

      await room.startPlaying();
      await learn();
      runZonedGuarded(
        () => room.resetRoom(
            Site(id: "other", liveSite: fake, logo: "", name: "别的"), "2"),
        (_, __) {},
      );
      expect(room.lineMemory.bad, isEmpty);
      expect(room.lineMemory.lastPlayed, isNull);
    });
  });
}
