import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_app/app/controller/app_settings_controller.dart';
import 'package:simple_live_app/app/play_prefs.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_app/modules/live_room/live_room_controller.dart';
import 'package:simple_live_app/modules/live_room/live_room_playback.dart';
import 'package:simple_live_app/modules/mine/parse/parse_controller.dart';
import 'package:simple_live_core/simple_live_core.dart';

import 'fakes/fake_player.dart';

// 清晰度的名字和实际播的要是同一档：
// 连着换、换的时候在重连或继续、没换成、换直播间、刷新、平台给的不是选的那一档、
// 自动选不选只有声音的一档

/// 不读本地存储的设置
class _TestSettings extends AppSettingsController {
  @override
  // ignore: must_call_super
  void onInit() {}

  @override
  void enterRoomContext(RoomContext context) {}
}

/// 假的平台：每一档的地址可以卡住、出错、不给，也可以给别的一档
class _Site extends LiveSite {
  final calls = <String>[];
  bool live = true;
  List<LivePlayQuality> list = [
    for (var name in const ["原画", "高清", "流畅"])
      LivePlayQuality(quality: name, data: name),
  ];

  /// 读清晰度列表要等它；读列表时抛的错
  Completer<void>? listGate;
  Object? listError;

  /// 取这一档的地址要等它
  final gates = <String, Completer<void>>{};

  /// 取这一档的地址出错（抛 [error]）、没有地址
  final failing = <String>{};
  final empty = <String>{};
  Object error = CoreError("平台说不行");

  /// 请求这一档时平台实际给的那一档和原因
  final served = <String, (String, String?)>{};

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) async {
    calls.add("detail");
    return LiveRoomDetail(
      roomId: roomId,
      title: "标题",
      cover: "",
      userName: "主播",
      userAvatar: "",
      online: 0,
      status: live,
      url: "",
    );
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites(
      {required LiveRoomDetail detail}) async {
    calls.add("qualities");
    await listGate?.future;
    if (listError != null) {
      throw listError!;
    }
    return List.of(list);
  }

  @override
  Future<LivePlayUrl> getPlayUrls(
      {required LiveRoomDetail detail, required LivePlayQuality quality}) async {
    var name = quality.quality;
    calls.add("urls:$name");
    await gates[name]?.future;
    if (failing.contains(name)) {
      throw error;
    }
    if (empty.contains(name)) {
      return LivePlayUrl(urls: []);
    }
    var given = served[name];
    return LivePlayUrl(
      urls: ["https://a/${given?.$1 ?? name}.flv", "https://b/$name.flv"],
      headers: {"referer": "https://a/"},
      servedQuality: given?.$1,
      servedNote: given?.$2,
    );
  }
}

/// 直播间：不连播放器。打开地址时记下“显示的名字|地址”，提示和系统消息也记下
class _Room extends LiveRoomController {
  _Room(this.fake, {String siteId = "test"})
      : super(
          pSite: Site(id: siteId, liveSite: fake, logo: "", name: "测试"),
          pRoomId: "1",
        ) {
    toast = toasts.add;
  }
  final _Site fake;
  final opened = <String>[];
  final toasts = <String>[];
  final sys = <String>[];
  final recovers = <String>[];

  /// 为 true 时断流重连只记下来，不真的去连
  bool stubRecover = true;

  @override
  // ignore: overridden_fields
  final Player player = FakePlayer();

  FakePlayer get fakePlayer => player as FakePlayer;

  @override
  Future<void> openPlaylist({int startIndex = 0}) async {
    opened.add("${currentQualityInfo.value}|${playUrls[startIndex]}");
    fakePlayer.setPlaying(true);
  }

  @override
  void addSysMsg(String msg) => sys.add(msg);

  @override
  Future<void> recoverPlayback(String reason) async {
    if (stubRecover) {
      recovers.add(reason);
      return;
    }
    await super.recoverPlayback(reason);
  }

  /// 已经在播第 [quality] 档
  Future<void> startPlaying({int quality = 2}) async {
    detail.value = await fake.getRoomDetail(roomId: "1");
    liveStatus.value = true;
    qualites.value = await fake.getPlayQualites(detail: detail.value!);
    expect(await openQuality(quality), isTrue);
    fake.calls.clear();
    opened.clear();
    sys.clear();
    toasts.clear();
  }

  /// 换到另一个直播间（测试里没有界面，之后的加载一开始就停下，错误不管）
  void switchRoom(String roomId, {String siteId = "other"}) {
    runZonedGuarded(
      () => resetRoom(
          Site(id: siteId, liveSite: fake, logo: "", name: "别的"), roomId),
      (_, __) {},
    );
  }
}

Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _TestSettings settings;
  late _Site fake;
  late _Room room;

  setUp(() {
    Get.testMode = true;
    settings = Get.put<AppSettingsController>(_TestSettings()) as _TestSettings;
    PlayPrefs.instance = PlayPrefs.forTest();
    fake = _Site();
    room = _Room(fake);
    room.initLivePause();
  });
  tearDown(() {
    room.livePause.dispose();
    PlayPrefs.instance = null;
    Get.reset();
  });

  group("换清晰度", () {
    test("地址取到以后名字才换；换成以后记下选的那一档", () async {
      await room.startPlaying(quality: 2);
      expect(room.currentQualityInfo.value, "流畅");
      fake.gates["原画"] = Completer();
      var switching = room.switchQualityManually(0);
      await settle();
      // 还在取地址：播的、显示的、选中的都还是原来那一档
      expect(room.currentQualityInfo.value, "流畅");
      expect(room.currentQuality, 2);
      expect(room.opened, isEmpty);
      expect(PlayPrefs.instance.remembered("test", cellular: false), isNull);
      fake.gates["原画"]!.complete();
      await switching;
      expect(room.opened, ["原画|https://a/原画.flv"]);
      expect(room.currentQuality, 0);
      expect(room.currentLineIndex, 0);
      expect(PlayPrefs.instance.remembered("test", cellular: false)!.name, "原画");
    });

    test("连着换两次，先点的后回来：只有后点的那一档生效", () async {
      await room.startPlaying(quality: 2);
      fake.gates["原画"] = Completer();
      var first = room.switchQualityManually(0);
      await settle();
      await room.switchQualityManually(1);
      expect(room.opened, ["高清|https://a/高清.flv"]);
      // 先点的那次这时才回来：不用
      fake.gates["原画"]!.complete();
      await first;
      await settle();
      expect(room.opened, ["高清|https://a/高清.flv"]);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.currentQuality, 1);
      expect(room.playUrls.first, "https://a/高清.flv");
      expect(PlayPrefs.instance.remembered("test", cellular: false)!.name, "高清");
    });

    test("连着换两次，先点的先回来：先点的那一档不打开，最后是后点的", () async {
      await room.startPlaying(quality: 2);
      fake.gates["原画"] = Completer();
      fake.gates["高清"] = Completer();
      var first = room.switchQualityManually(0);
      await settle();
      var second = room.switchQualityManually(1);
      await settle();
      fake.gates["原画"]!.complete();
      await first;
      await settle();
      // 先点的回来时已经又点了别的：不用
      expect(room.opened, isEmpty);
      expect(room.currentQualityInfo.value, "流畅");
      fake.gates["高清"]!.complete();
      await second;
      expect(room.opened, ["高清|https://a/高清.flv"]);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.currentQuality, 1);
      expect(PlayPrefs.instance.remembered("test", cellular: false)!.name, "高清");
    });

    test("刚进直播间自动取的一档还没回来就换了一档、没换成：回头取自动选的那一档", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      // 自动选的是高清，取得慢
      fake.gates["高清"] = Completer();
      room.getPlayQualites();
      await settle();
      expect(room.currentQuality, 1);
      fake.failing.add("原画");
      await room.switchQualityManually(0);
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
      // 原来那次的回答这时才到：已经作废，回头另取的那一次接着等
      expect(fake.calls.where((e) => e == "urls:高清"), hasLength(2));
      fake.gates["高清"]!.complete();
      await settle();
      expect(room.opened, ["高清|https://a/高清.flv"]);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.currentQuality, 1);
      expect(PlayPrefs.instance.remembered("test", cellular: false), isNull);
    });

    test("回头取的那一档也没取到：提示一次，不再往回找", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      fake.gates["高清"] = Completer();
      room.getPlayQualites();
      await settle();
      fake.failing.addAll(["原画", "高清"]);
      await room.switchQualityManually(0);
      fake.gates["高清"]!.complete();
      await settle();
      expect(fake.calls.where((e) => e.startsWith("urls:")),
          ["urls:高清", "urls:原画", "urls:高清"]);
      expect(room.toasts, hasLength(2));
      expect(room.opened, isEmpty);
      expect(room.recovers, isEmpty);
    });

    test("自动取的一档已经回来了再换、没换成：不回头另取", () async {
      await room.startPlaying(quality: 1);
      fake.failing.add("原画");
      await room.switchQualityManually(0);
      expect(fake.calls, ["urls:原画"]);
      expect(room.opened, isEmpty);
      // 刚进直播间、自动取的和手动点的是同一档：也不另取
      var fresh = _Room(fake)..initLivePause();
      addTearDown(fresh.livePause.dispose);
      fresh.detail.value = await fake.getRoomDetail(roomId: "1");
      fresh.liveStatus.value = true;
      fake.calls.clear();
      fake.failing.add("高清");
      fake.gates["高清"] = Completer();
      fresh.getPlayQualites();
      await settle();
      var again = fresh.switchQualityManually(1);
      await settle();
      fake.gates["高清"]!.complete();
      await again;
      await settle();
      expect(fake.calls.where((e) => e == "urls:高清"), hasLength(2));
      expect(fresh.opened, isEmpty);
    });

    test("自动取的一档还没回来，连着换了两档、后一档没换成：回头取自动选的那一档，不取先点的", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      fake.gates["高清"] = Completer();
      room.getPlayQualites();
      await settle();
      // 先点原画（取得慢），又点流畅（没取到）
      fake.gates["原画"] = Completer();
      fake.failing.addAll(["原画", "流畅"]);
      var first = room.switchQualityManually(0);
      await settle();
      await room.switchQualityManually(2);
      // 原画是用户自己放弃的，回头取的是自动选的高清
      expect(fake.calls.where((e) => e.startsWith("urls:")),
          ["urls:高清", "urls:原画", "urls:流畅", "urls:高清"]);
      fake.gates["高清"]!.complete();
      fake.gates["原画"]!.complete();
      await first;
      await settle();
      expect(room.opened, ["高清|https://a/高清.flv"]);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.currentQuality, 1);
      // 先点的那次已经作废：它没取到不再提示
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
    });

    test("自动取的一档已经没取到，再换一档也没取到：只提示，不回头再取自动选的那一档", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      fake.failing.addAll(["高清", "原画"]);
      room.getPlayQualites();
      await settle();
      expect(room.toasts, hasLength(1));
      await room.switchQualityManually(0);
      await settle();
      expect(fake.calls.where((e) => e.startsWith("urls:")),
          ["urls:高清", "urls:原画"]);
      expect(room.toasts, hasLength(2));
      expect(room.opened, isEmpty);
    });

    test("换的一档还没回来时点了继续、已经播起来，之后这一档没取到：不另取，也不重连", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      fake.gates["高清"] = Completer();
      room.getPlayQualites();
      await settle();
      fake.gates["原画"] = Completer();
      fake.failing.add("原画");
      var switching = room.switchQualityManually(0);
      await settle();
      // 这时点继续：它照选中的高清读，读到以后播起来
      var resuming = room.resumeLive();
      await settle();
      fake.gates["高清"]!.complete();
      await resuming;
      expect(room.opened, ["高清|https://a/高清.flv"]);
      // 继续打开的还在缓冲的时候，原画那次回来了，没取到
      room.fakePlayer.setPlaying(false);
      fake.gates["原画"]!.complete();
      await switching;
      await settle();
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
      // 高清只取过两次（自动的那次、继续的那次），在播的没有被重开
      expect(fake.calls.where((e) => e == "urls:高清"), hasLength(2));
      expect(room.opened, ["高清|https://a/高清.flv"]);
      expect(room.recovers, isEmpty);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.currentQuality, 1);
    });

    test("回头取自动选的那一档时按名字找：列表换过位置也取得对，列表里没有了就不取", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      fake.gates["高清"] = Completer();
      room.getPlayQualites();
      await settle();
      fake.gates["原画"] = Completer();
      fake.failing.add("原画");
      var switching = room.switchQualityManually(0);
      await settle();
      // 等的时候列表换了：高清从第 2 个变成第 1 个
      room.qualites.value = [
        for (var name in const ["高清", "超清"])
          LivePlayQuality(quality: name, data: name),
      ];
      fake.gates["原画"]!.complete();
      await switching;
      await settle();
      expect(fake.calls.where((e) => e.startsWith("urls:")),
          ["urls:高清", "urls:原画", "urls:高清"]);

      // 列表里已经没有自动选的那一档：不取别的
      var fresh = _Room(fake)..initLivePause();
      addTearDown(fresh.livePause.dispose);
      fresh.detail.value = await fake.getRoomDetail(roomId: "1");
      fresh.liveStatus.value = true;
      fake.calls.clear();
      fake.gates["高清"] = Completer();
      fake.gates["原画"] = Completer();
      fresh.getPlayQualites();
      await settle();
      var again = fresh.switchQualityManually(0);
      await settle();
      fresh.qualites.value = [
        for (var name in const ["蓝光", "超清"])
          LivePlayQuality(quality: name, data: name),
      ];
      fake.gates["原画"]!.complete();
      await again;
      await settle();
      expect(fake.calls.where((e) => e.startsWith("urls:")),
          ["urls:高清", "urls:原画"]);
      expect(fresh.opened, isEmpty);
    });

    test("换清晰度还没取到，重连读到的新列表里已经没有这一档：取到的不用，提示重新选", () async {
      await room.startPlaying(quality: 2);
      room.stubRecover = false;
      room.fakePlayer.setPlaying(false);
      var recovering = room.recoverPlayback("直播断流了");
      await settle();
      fake.gates["高清"] = Completer();
      var switching = room.switchQualityManually(1);
      await settle();
      // 重连读到的列表里没有高清了
      fake.list = [
        for (var name in const ["原画", "超清", "流畅"])
          LivePlayQuality(quality: name, data: name),
      ];
      await recovering;
      expect(room.opened, ["流畅|https://a/流畅.flv"]);
      room.toasts.clear();
      fake.gates["高清"]!.complete();
      await switching;
      await settle();
      // 高清的地址不用：播的、显示的、选中的、记住的都还是流畅那一边的
      expect(room.opened, ["流畅|https://a/流畅.flv"]);
      expect(room.currentQualityInfo.value, "流畅");
      expect(room.currentQuality, 2);
      expect(room.toasts, ["清晰度列表已更新，请重新选择"]);
      expect(PlayPrefs.instance.remembered("test", cellular: false), isNull);
    });

    test("没换成（平台报错）：原来的照旧播，名字、线路不变，不记，提示带上原因", () async {
      await room.startPlaying(quality: 1);
      var urls = List.of(room.playUrls);
      fake.failing.add("原画");
      await room.switchQualityManually(0);
      expect(room.opened, isEmpty);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.currentQuality, 1);
      expect(room.playUrls, urls);
      expect(room.currentLineIndex, 0);
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
      expect(PlayPrefs.instance.remembered("test", cellular: false), isNull);
      // 原来的还在播：不用重连
      expect(room.recovers, isEmpty);
    });

    test("没换成（没有地址）：也一样；原来的已经断了时交给断流重连", () async {
      await room.startPlaying(quality: 1);
      fake.empty.add("原画");
      await room.switchQualityManually(0);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.toasts, ["获取不到播放地址"]);
      expect(room.recovers, isEmpty);

      room.fakePlayer.setPlaying(false);
      await room.switchQualityManually(0);
      expect(room.recovers, ["播放出错"]);
      expect(room.currentQuality, 1);
    });

    test("刚进直播间第一次就没取到：只提示，不去重连（还没有在播的）；按钮上显示“清晰度”", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      fake.failing.addAll(["原画", "高清", "流畅"]);
      room.getPlayQualites();
      await settle();
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
      expect(room.recovers, isEmpty);
      expect(room.currentQualityInfo.value, "");
      expect(room.opened, isEmpty);
      // 名字是空的：按钮上不能什么都不显示（点它才能换一档试试）
      expect(room.qualityLabel, "清晰度");
      // 要的是哪一档已经标上；没有在播的，列表里什么都不注明
      expect(room.currentQuality, 1);
      for (var i = 0; i < 3; i++) {
        expect(room.qualityRowNote(i), isNull);
      }
      // 换一档取到了：按钮上是它的名字
      await room.switchQualityManually(2);
      expect(room.opened, isEmpty);
      fake.failing.clear();
      await room.switchQualityManually(2);
      expect(room.qualityLabel, "流畅");
    });

    test("继续播放还没读完的时候换了清晰度：继续那次作废，名字是新选的那一档", () async {
      await room.startPlaying(quality: 2);
      await room.pauseLive();
      fake.listGate = Completer();
      var resuming = room.resumeLive();
      await settle();
      expect(fake.calls, ["detail", "qualities"]);
      await room.switchQualityManually(0);
      expect(room.opened, ["原画|https://a/原画.flv"]);
      fake.listGate!.complete();
      await resuming;
      await settle();
      // 继续那次读到的是原来的“流畅”：不再打开，名字不换回去
      expect(room.opened, ["原画|https://a/原画.flv"]);
      expect(room.currentQualityInfo.value, "原画");
      expect(room.currentQuality, 0);
      expect(fake.calls.where((e) => e == "urls:流畅"), isEmpty);
    });

    test("换清晰度还没取到的时候点了继续：换成以后继续那次作废，不换回原来那一档", () async {
      await room.startPlaying(quality: 2);
      await room.pauseLive();
      fake.gates["原画"] = Completer();
      var switching = room.switchQualityManually(0);
      await settle();
      // 这时点继续：它拿的是原来的“流畅”，正等着读清晰度
      fake.listGate = Completer();
      var resuming = room.resumeLive();
      await settle();
      expect(fake.calls, ["urls:原画", "detail", "qualities"]);
      fake.gates["原画"]!.complete();
      await switching;
      expect(room.opened, ["原画|https://a/原画.flv"]);
      fake.listGate!.complete();
      await resuming;
      await settle();
      expect(room.opened, ["原画|https://a/原画.flv"]);
      expect(fake.calls.where((e) => e == "urls:流畅"), isEmpty);
      expect(room.currentQualityInfo.value, "原画");
      expect(room.currentQuality, 0);
      expect(PlayPrefs.instance.remembered("test", cellular: false)!.name, "原画");
    });

    test("换清晰度没换成的时候点了继续：继续照原来那一档接着播", () async {
      await room.startPlaying(quality: 2);
      await room.pauseLive();
      room.fakePlayer.setPlaying(false);
      fake.gates["原画"] = Completer();
      fake.failing.add("原画");
      var switching = room.switchQualityManually(0);
      await settle();
      var resuming = room.resumeLive();
      await resuming;
      expect(room.opened, ["流畅|https://a/流畅.flv"]);
      fake.gates["原画"]!.complete();
      await switching;
      await settle();
      expect(room.opened, ["流畅|https://a/流畅.flv"]);
      expect(room.currentQualityInfo.value, "流畅");
      expect(room.recovers, isEmpty);
    });

    test("继续播放还在读地址的时候换清晰度没换成：不另起重连，继续那次照常打开", () async {
      await room.startPlaying(quality: 2);
      await room.pauseLive();
      room.fakePlayer.setPlaying(false);
      fake.gates["原画"] = Completer();
      fake.failing.add("原画");
      var switching = room.switchQualityManually(0);
      await settle();
      // 点了继续，它读清晰度列表读得慢
      fake.listGate = Completer();
      var resuming = room.resumeLive();
      await settle();
      expect(room.livePause.resuming, isTrue);
      // 这时原画那次回来了，没取到。播放器没在播是因为继续还没读完，不是原来的断了
      fake.gates["原画"]!.complete();
      await switching;
      await settle();
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
      expect(room.recovers, isEmpty);
      fake.listGate!.complete();
      await resuming;
      expect(room.opened, ["流畅|https://a/流畅.flv"]);
      expect(room.recovers, isEmpty);
      expect(room.currentQualityInfo.value, "流畅");
    });

    test("断流重连还没完的时候换了清晰度：重连那次作废", () async {
      await room.startPlaying(quality: 2);
      room.stubRecover = false;
      room.fakePlayer.setPlaying(false);
      var recovering = room.recoverPlayback("直播断流了");
      await settle();
      expect(room.recovering, isTrue);
      await room.switchQualityManually(0);
      expect(room.opened, ["原画|https://a/原画.flv"]);
      await recovering;
      await settle();
      expect(room.opened, ["原画|https://a/原画.flv"]);
      expect(room.currentQualityInfo.value, "原画");
      expect(fake.calls.where((e) => e == "urls:流畅"), isEmpty);
      expect(room.recovering, isFalse);
    });

    test("断流重连的时候换清晰度没换成：重连照旧进行，接着连上原来那一档", () async {
      await room.startPlaying(quality: 2);
      room.stubRecover = false;
      room.fakePlayer.setPlaying(false);
      var recovering = room.recoverPlayback("直播断流了");
      await settle();
      expect(room.recovering, isTrue);
      fake.failing.add("原画");
      await room.switchQualityManually(0);
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
      // 没换成：重连没有被打断，也没有另起一次
      expect(room.recovering, isTrue);
      expect(room.sys.where((e) => e.contains("正在重新连接")), hasLength(1));
      await recovering;
      expect(room.opened, ["流畅|https://a/流畅.flv"]);
      expect(room.recovering, isFalse);
      expect(room.currentQualityInfo.value, "流畅");
      expect(room.currentQuality, 2);
    });

    test("重连正读着清晰度的时候点了换清晰度（还没取到）：重连先接上原来那一档，换成以后是新选的",
        () async {
      await room.startPlaying(quality: 2);
      room.stubRecover = false;
      room.fakePlayer.setPlaying(false);
      fake.listGate = Completer();
      var recovering = room.recoverPlayback("直播断流了");
      // 重连先等一秒再读直播间和清晰度
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(fake.calls, ["detail", "qualities"]);
      fake.gates["原画"] = Completer();
      var switching = room.switchQualityManually(0);
      await settle();
      fake.listGate!.complete();
      await recovering;
      await settle();
      expect(room.opened, ["流畅|https://a/流畅.flv"]);
      expect(room.currentQualityInfo.value, "流畅");
      fake.gates["原画"]!.complete();
      await switching;
      expect(room.opened, ["流畅|https://a/流畅.flv", "原画|https://a/原画.flv"]);
      expect(room.currentQualityInfo.value, "原画");
      expect(room.currentQuality, 0);
    });

    test("换清晰度的时候换了直播间：取到的是原来那个直播间的，不用", () async {
      await room.startPlaying(quality: 2);
      fake.gates["原画"] = Completer();
      var switching = room.switchQualityManually(0);
      await settle();
      room.switchRoom("2");
      await settle();
      // 新直播间的清晰度已经读到，里面也有“原画”：原来那个直播间的地址照样不能用
      room.detail.value = await fake.getRoomDetail(roomId: "2");
      room.liveStatus.value = true;
      room.qualites.value = List.of(fake.list);
      room.toasts.clear();
      fake.gates["原画"]!.complete();
      await switching;
      await settle();
      expect(room.opened, isEmpty);
      expect(room.playUrls, isEmpty);
      expect(room.currentQualityInfo.value, "");
      expect(room.toasts, isEmpty);
      expect(PlayPrefs.instance.remembered("test", cellular: false), isNull);
    });

    test("读清晰度的时候刷新了：上一次读到的不用，只取一次地址", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      fake.calls.clear();
      fake.listGate = Completer();
      room.getPlayQualites();
      await settle();
      // 刷新：测试里没有 SmartDialog，之后的 loadData 一开始就停下（错误不管）
      runZonedGuarded(room.refreshRoom, (_, __) {});
      await settle();
      fake.listGate!.complete();
      await settle();
      expect(fake.calls.where((e) => e.startsWith("urls:")), isEmpty);
      expect(room.opened, isEmpty);
    });
  });

  group("换直播间、刷新", () {
    test("换直播间：原来的清晰度、线路马上清掉，新的读到以前没有可选的", () async {
      await room.startPlaying(quality: 0);
      expect(room.playUrls, hasLength(2));
      room.switchRoom("2");
      expect(room.qualites, isEmpty);
      expect(room.currentQuality, -1);
      expect(room.servedQuality, -1);
      expect(room.currentQualityInfo.value, "");
      expect(room.qualityLabel, "清晰度");
      expect(room.playUrls, isEmpty);
      expect(room.playHeaders, isNull);
      expect(room.currentLineIndex, -1);
      expect(room.currentLineInfo.value, "");
    });

    test("换到的直播间取不到地址：只提示，不当成原来在播的去重连", () async {
      await room.startPlaying(quality: 0);
      room.switchRoom("2");
      await settle();
      room.toasts.clear();
      room.detail.value = await fake.getRoomDetail(roomId: "2");
      room.liveStatus.value = true;
      room.fakePlayer.setPlaying(false);
      fake.failing.addAll(["原画", "高清", "流畅"]);
      room.getPlayQualites();
      await settle();
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
      expect(room.recovers, isEmpty);
      expect(room.playUrls, isEmpty);
      expect(room.currentQualityInfo.value, "");
    });

    test("换到别的直播间又换回来：平台给的不是选的那一档时再说明一次", () async {
      fake.served["原画"] = ("高清", null);
      settings.qualityLevel.value = 2;
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      room.getPlayQualites();
      await settle();
      expect(room.sys, ["实际播放的是「高清」，平台没有提供「原画」"]);
      // 换到别的直播间（没读到清晰度），再换回原来的平台和房间
      room.switchRoom("2");
      await settle();
      room.switchRoom("1", siteId: "test");
      await settle();
      room.sys.clear();
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      room.getPlayQualites();
      await settle();
      expect(room.sys, ["实际播放的是「高清」，平台没有提供「原画」"]);
    });

    test("换直播间以前平台给的不是选的那一档：新直播间里重新说明", () async {
      fake.served["原画"] = ("高清", null);
      await room.startPlaying(quality: 0);
      room.switchRoom("2");
      await settle();
      expect(room.qualityNotServed(0), isFalse);
      room.sys.clear();
      room.detail.value = await fake.getRoomDetail(roomId: "2");
      room.liveStatus.value = true;
      settings.qualityLevel.value = 2;
      room.getPlayQualites();
      await settle();
      expect(room.sys, ["实际播放的是「高清」，平台没有提供「原画」"]);
    });

    test("刷新后新选的一档没取到：原来的照旧播，列表里注明正在播的是原来那一档", () async {
      await room.startPlaying(quality: 2);
      // 设置是最高：刷新后要的是原画
      settings.qualityLevel.value = 2;
      fake.failing.add("原画");
      room.getPlayQualites();
      await settle();
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
      expect(room.opened, isEmpty);
      expect(room.currentQualityInfo.value, "流畅");
      // 选的是原画（断流重连照它来），正在播的是流畅
      expect(room.currentQuality, 0);
      expect(room.servedQuality, 2);
      expect(room.playingQuality, 2);
      // 这次是没取到，不是平台给了别的一档：不说“平台没有提供这一档”
      expect(room.qualityNotServed(0), isFalse);
      expect(room.qualityRowNote(0), isNull);
      expect(room.qualityRowNote(1), isNull);
      expect(room.qualityRowNote(2), "正在播放");
      expect(room.recovers, isEmpty);
    });

    test("刷新时新选的一档还在取：列表里正在播的还是原来那一档，取到以后换过去", () async {
      await room.startPlaying(quality: 2);
      settings.qualityLevel.value = 2;
      fake.gates["原画"] = Completer();
      room.getPlayQualites();
      await settle();
      expect(room.currentQuality, 0);
      expect(room.qualityRowNote(2), "正在播放");
      expect(room.qualityRowNote(0), isNull);
      fake.gates["原画"]!.complete();
      await settle();
      expect(room.opened, ["原画|https://a/原画.flv"]);
      expect(room.servedQuality, -1);
      expect(room.qualityRowNote(2), isNull);
    });

    test("平台给的不是选的那一档时刷新：新的地址取到以前不说“平台没有提供这一档”", () async {
      fake.served["原画"] = ("高清", null);
      await room.startPlaying(quality: 0);
      expect(room.qualityRowNote(0), "平台没有提供这一档");
      settings.qualityLevel.value = 2;
      fake.gates["原画"] = Completer();
      room.getPlayQualites();
      await settle();
      // 还在取：选的是原画，正在播的还是上次给的高清
      expect(room.currentQuality, 0);
      expect(room.qualityRowNote(0), isNull);
      expect(room.qualityRowNote(1), "正在播放");
      fake.gates["原画"]!.complete();
      await settle();
      // 这次平台还是给的高清
      expect(room.qualityRowNote(0), "平台没有提供这一档");
      expect(room.qualityRowNote(1), "正在播放");
    });

    test("刷新后选的还是正在播的那一档：不用注明", () async {
      await room.startPlaying(quality: 1);
      settings.qualityLevel.value = 1;
      fake.gates["高清"] = Completer();
      room.getPlayQualites();
      await settle();
      expect(room.currentQuality, 1);
      expect(room.servedQuality, -1);
      for (var i = 0; i < 3; i++) {
        expect(room.qualityRowNote(i), isNull);
      }
      fake.gates["高清"]!.complete();
      await settle();
    });
  });

  group("平台给的不是选的那一档", () {
    test("显示实际给的那一档；选的不变，列表里选中的是它，给的那一档注明正在播放；说明一次，自己点的再提示",
        () async {
      fake.served["原画"] = ("高清", "未登录时不提供这一档");
      await room.startPlaying(quality: 2);
      await room.switchQualityManually(0);
      // 播的是平台给的地址，显示的是平台给的那一档
      expect(room.opened, ["高清|https://a/高清.flv"]);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.qualityLabel, "高清");
      // 选的还是原画：重连、记住上次都照它来
      expect(room.currentQuality, 0);
      expect(room.servedQuality, 1);
      expect(room.playingQuality, 1);
      expect(room.qualityNotServed(0), isTrue);
      expect(room.qualityNotServed(1), isFalse);
      expect(room.qualityPlayingInstead(1), isTrue);
      expect(room.qualityPlayingInstead(0), isFalse);
      expect(room.qualityRowNote(0), "平台没有提供这一档");
      expect(room.qualityRowNote(1), "正在播放");
      expect(room.qualityRowNote(2), isNull);
      expect(PlayPrefs.instance.remembered("test", cellular: false)!.name, "原画");
      const text = "实际播放的是「高清」：未登录时不提供这一档";
      expect(room.sys, [text]);
      expect(room.toasts, [text]);

      // 重连：还是请求选的那一档；平台还是给别的，聊天区不再说一遍
      room.stubRecover = false;
      room.fakePlayer.setPlaying(false);
      await room.recoverPlayback("直播断流了");
      expect(fake.calls.last, "urls:原画");
      expect(room.currentQualityInfo.value, "高清");
      expect(room.currentQuality, 0);
      expect(room.sys.where((e) => e == text), hasLength(1));
      expect(room.toasts, [text]);
    });

    test("改选平台给的那一档：选的换成它，不再注明", () async {
      fake.served["原画"] = ("高清", null);
      await room.startPlaying(quality: 0);
      expect(room.qualityRowNote(1), "正在播放");
      await room.switchQualityManually(1);
      expect(room.currentQuality, 1);
      expect(room.servedQuality, -1);
      expect(room.qualityNotServed(0), isFalse);
      for (var i = 0; i < 3; i++) {
        expect(room.qualityRowNote(i), isNull);
      }
      expect(PlayPrefs.instance.remembered("test", cellular: false)!.name, "高清");
    });

    test("重连时平台给了选的那一档：名字换回来，下次再没给时再说明", () async {
      fake.served["原画"] = ("高清", null);
      await room.startPlaying(quality: 0);
      // 进直播间时自动取的：只在聊天区说，不弹提示
      expect(room.currentQualityInfo.value, "高清");
      fake.served.clear();
      room.stubRecover = false;
      room.fakePlayer.setPlaying(false);
      await room.recoverPlayback("直播断流了");
      expect(room.currentQualityInfo.value, "原画");
      expect(room.servedQuality, -1);
      expect(room.qualityNotServed(0), isFalse);
      expect(room.opened.last, startsWith("原画|https://"));

      fake.served["原画"] = ("高清", null);
      room.recoverAttempts = 0;
      room.fakePlayer.setPlaying(false);
      room.sys.clear();
      await room.recoverPlayback("直播断流了");
      expect(room.sys.last, "实际播放的是「高清」，平台没有提供「原画」");
    });

    test("进直播间时自动选的那一档没给：聊天区说明，不弹提示", () async {
      fake.served["原画"] = ("高清", "未登录时不提供这一档");
      settings.qualityLevel.value = 2;
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      room.getPlayQualites();
      await settle();
      expect(room.currentQualityInfo.value, "高清");
      expect(room.currentQuality, 0);
      expect(room.sys, ["实际播放的是「高清」：未登录时不提供这一档"]);
      expect(room.toasts, isEmpty);
    });

    test("给的那一档不在列表里：照样显示它的名字；和选的同名、空的不算", () async {
      fake.served["原画"] = ("蓝光4M", null);
      await room.startPlaying(quality: 0);
      expect(room.currentQualityInfo.value, "蓝光4M");
      expect(room.servedQuality, -1);
      expect(room.playingQuality, 0);
      expect(room.qualityNotServed(0), isTrue);
      expect(room.qualityRowNote(0), "平台没有提供这一档");

      fake.served["高清"] = ("高清", "不该出现");
      room.sys.clear();
      room.toasts.clear();
      await room.switchQualityManually(1);
      expect(room.currentQualityInfo.value, "高清");
      expect(room.qualityNotServed(1), isFalse);
      expect(room.servedQuality, -1);
      expect(room.sys, isEmpty);
      expect(room.toasts, isEmpty);
      fake.served["流畅"] = ("", "不该出现");
      room.sys.clear();
      await room.switchQualityManually(2);
      expect(room.currentQualityInfo.value, "流畅");
      expect(room.sys, isEmpty);
    });

    test("平台、直播源给的原因有译文时换成界面语言", () async {
      CoreText.lookup = (key) => const {
            "已关闭「播放时使用登录账号」，按游客播放": "Guest playback (login is off)",
            "实际播放的是「{served}」：{note}": "Playing {served}: {note}",
          }[key];
      addTearDown(() => CoreText.lookup = null);
      fake.served["原画"] = ("高清", PlayLogin.offNote);
      await room.startPlaying(quality: 2);
      await room.switchQualityManually(0);
      expect(room.toasts, ["Playing 高清: Guest playback (login is off)"]);
    });

    test("YouTube 的中转中途换了一档：照样更新显示的清晰度，地址、线路不动，不重新打开", () async {
      var yt = _Room(fake, siteId: "youtube");
      yt.initLivePause();
      addTearDown(yt.livePause.dispose);
      await yt.startPlaying(quality: 0);
      var url = yt.playUrls.first;
      const note = "所选清晰度现已不可用，已改为最接近的一档";
      yt.onRelayServed(YouTubeRelayServed(
          url: url, asked: "原画", servedQuality: "高清", servedNote: note));
      expect(yt.currentQualityInfo.value, "高清");
      expect(yt.currentQuality, 0);
      expect(yt.servedQuality, 1);
      expect(yt.qualityRowNote(0), "平台没有提供这一档");
      expect(yt.qualityRowNote(1), "正在播放");
      expect(yt.sys, ["实际播放的是「高清」：$note"]);
      expect(yt.toasts, isEmpty);
      expect(yt.opened, isEmpty);
      expect(yt.playUrls.first, url);
      // 又放回所选的那一档
      yt.onRelayServed(YouTubeRelayServed(url: url, asked: "原画"));
      expect(yt.currentQualityInfo.value, "原画");
      expect(yt.servedQuality, -1);
      expect(yt.qualityRowNote(0), isNull);
      // 不是正在播的地址、选的已经不是当时那一档：不管
      yt.onRelayServed(const YouTubeRelayServed(
          url: "http://127.0.0.1:1/other.m3u8",
          asked: "原画",
          servedQuality: "高清"));
      yt.onRelayServed(
          YouTubeRelayServed(url: url, asked: "流畅", servedQuality: "高清"));
      expect(yt.currentQualityInfo.value, "原画");
      // 别的平台的直播间不管
      await room.startPlaying(quality: 0);
      room.onRelayServed(YouTubeRelayServed(
          url: room.playUrls.first, asked: "原画", servedQuality: "高清"));
      expect(room.currentQualityInfo.value, "原画");
    });

    test("系统画中画放的不是选的那一档：聊天区说明一次，清晰度的显示不改", () async {
      await room.startPlaying(quality: 0);
      var asked = room.qualites[0];
      LivePlayUrl pip(String? served, [String? note]) => LivePlayUrl(
          urls: ["https://a/pip.m3u8"], servedQuality: served, servedNote: note);
      room.notePipServed(pip("高清", "画中画不支持 HEVC 编码，已改用 H.264 编码的一档"), asked);
      expect(room.sys, ["画中画播放的是「高清」：画中画不支持 HEVC 编码，已改用 H.264 编码的一档"]);
      // 同样的两档不再说
      room.notePipServed(pip("高清", "画中画不支持 HEVC 编码，已改用 H.264 编码的一档"), asked);
      expect(room.sys, hasLength(1));
      // 画中画结束后 mpv 放的还是选的那一档
      expect(room.currentQualityInfo.value, "原画");
      expect(room.currentQuality, 0);
      expect(room.servedQuality, -1);
      expect(room.qualityNotServed(0), isFalse);
      // 没说给的是哪一档、给的就是选的：不说
      room.notePipServed(pip(null), asked);
      room.notePipServed(pip(""), asked);
      room.notePipServed(pip("原画", "不该出现"), asked);
      expect(room.sys, hasLength(1));
      // 没有原因时只说是哪一档
      room.notePipServed(pip("流畅"), asked);
      expect(room.sys.last, "画中画播放的是「流畅」");
      // 换了直播间以后同样的两档再说一次
      room.switchRoom("2");
      room.notePipServed(pip("流畅"), asked);
      expect(room.sys.where((e) => e == "画中画播放的是「流畅」"), hasLength(2));
      // 换到别的直播间又换回来（同一个平台、同一个房间）：也再说一次
      room.notePipServed(pip("流畅"), asked);
      expect(room.sys.where((e) => e == "画中画播放的是「流畅」"), hasLength(2));
      room.switchRoom("3");
      room.switchRoom("2");
      room.notePipServed(pip("流畅"), asked);
      expect(room.sys.where((e) => e == "画中画播放的是「流畅」"), hasLength(3));
    });

    test("复制的直链、解析直链页：给的不是选的那一档时说明直链是哪一档", () {
      LivePlayUrl link(String? served, [String? note]) => LivePlayUrl(
          urls: ["https://a/x.flv"], servedQuality: served, servedNote: note);
      expect(LiveRoomController.servedLinkText(link(null), "原画"), isNull);
      expect(LiveRoomController.servedLinkText(link(" "), "原画"), isNull);
      expect(LiveRoomController.servedLinkText(link("原画", "x"), "原画"), isNull);
      expect(
        LiveRoomController.servedLinkText(link("蓝光4M"), "原画"),
        "直链实际是「蓝光4M」",
      );
      expect(
        LiveRoomController.servedLinkText(link("蓝光4M", "未登录时不提供"), "原画"),
        "直链实际是「蓝光4M」：未登录时不提供",
      );
    });

    test("解析直链页：直链是本机中转的地址（YouTube 等）时说明换个地方播不了", () {
      var plain = LivePlayUrl(urls: ["https://a/x.flv"]);
      expect(ParseController.linkNotes(plain, "原画"), isEmpty);
      var relay = LivePlayUrl(urls: ["http://127.0.0.1:50/yt/3/index.m3u8"]);
      expect(ParseController.linkNotes(relay, "1080p60"),
          ["直链是本机中转地址，仅在本 App 运行时可用"]);
      var both = LivePlayUrl(
        urls: ["http://127.0.0.1:50/yt/3/index.m3u8"],
        servedQuality: "720p60",
      );
      expect(ParseController.linkNotes(both, "1080p60"), [
        "直链实际是「720p60」",
        "直链是本机中转地址，仅在本 App 运行时可用",
      ]);
    });
  });

  group("自动选清晰度", () {
    List<LivePlayQuality> list(List<String> names) => [
          for (var name in names)
            LivePlayQuality(
                quality: name, data: name, audioOnly: name == "仅音频"),
        ];

    test("最高、中等、最低只在有画面的几档里选", () {
      var twitch = list(["1080p60(源画)", "720p60", "480p", "360p", "160p", "仅音频"]);
      expect(PlayPrefs.pickByLevel(twitch, 2), 0);
      expect(PlayPrefs.pickByLevel(twitch, 1), 2);
      expect(PlayPrefs.pickByLevel(twitch, 0), 4);
      // 只有源画和仅音频的直播间：三个设置都播源画
      var transmux = list(["1080p60(源画)", "仅音频"]);
      expect(PlayPrefs.pickByLevel(transmux, 2), 0);
      expect(PlayPrefs.pickByLevel(transmux, 1), 0);
      expect(PlayPrefs.pickByLevel(transmux, 0), 0);
      // 没有只有声音的一档时和原来一样
      var plain = list(["原画", "蓝光", "超清", "高清"]);
      expect(PlayPrefs.pickByLevel(plain, 2), 0);
      expect(PlayPrefs.pickByLevel(plain, 1), 2);
      expect(PlayPrefs.pickByLevel(plain, 0), 3);
      // 全是只有声音的：照整个列表选；空的返回 -1
      expect(PlayPrefs.pickByLevel(list(["仅音频"]), 0), 0);
      expect(PlayPrefs.pickByLevel(const [], 1), -1);
    });

    test("码率高、解码重的几档（YouTube 的 1440p、2160p）：手机上自动选时跳过，电脑照常选", () {
      addTearDown(() => PlayPrefs.debugSkipHeavy = null);
      var youtube = [
        LivePlayQuality(quality: "2160p60", data: "itag:315", heavy: true),
        LivePlayQuality(quality: "1440p60", data: "itag:308", heavy: true),
        ...list(["1080p60", "720p60", "480p"]),
      ];
      // 电脑：最高就是 2160p60
      PlayPrefs.debugSkipHeavy = false;
      expect(PlayPrefs.pickByLevel(youtube, 2), 0);
      expect(PlayPrefs.pickByLevel(youtube, 1), 2);
      expect(PlayPrefs.pickByLevel(youtube, 0), 4);
      // 手机、平板：在剩下的几档里选，最高是 1080p60
      PlayPrefs.debugSkipHeavy = true;
      expect(PlayPrefs.pickByLevel(youtube, 2), 2);
      expect(PlayPrefs.pickByLevel(youtube, 1), 3);
      expect(PlayPrefs.pickByLevel(youtube, 0), 4);
      // 只有这几档有画面时照常选，不落到只有声音的一档上
      var onlyHeavy = [
        LivePlayQuality(quality: "2160p60", data: "itag:315", heavy: true),
        ...list(["仅音频"]),
      ];
      expect(PlayPrefs.pickByLevel(onlyHeavy, 2), 0);
      expect(PlayPrefs.pickByLevel(onlyHeavy, 0), 0);
    });

    test("记住的清晰度按位置找时，手机上也不落在 1440p、2160p 上；按名字记的照用", () {
      addTearDown(() => PlayPrefs.debugSkipHeavy = null);
      // 4K 30 帧的直播间：名字和 60 帧频道的不一样，记住的只能按位置找
      var youtube = [
        LivePlayQuality(quality: "2160p", data: "itag:313", heavy: true),
        LivePlayQuality(quality: "1440p", data: "itag:271", heavy: true),
        ...list(["1080p", "720p", "480p", "仅音频"]),
      ];
      PlayPrefs.debugSkipHeavy = true;
      // 上次在别的频道选的是最高的 1080p60（位置 0）、第二档 720p60（位置 1）
      expect(
        RememberedQuality.resolve(youtube, const RememberedQuality("1080p60", 0)),
        2,
      );
      expect(
        RememberedQuality.resolve(youtube, const RememberedQuality("720p60", 1)),
        2,
      );
      expect(PlayPrefs.videoIndexNear(youtube, 0), 2);
      expect(PlayPrefs.videoIndexNear(youtube, 3), 3);
      // 落在只有声音的一档上：照旧往高的方向找
      expect(PlayPrefs.videoIndexNear(youtube, 5), 4);
      // 用户自己在手机上选过 2160p：按名字找得到，照用
      expect(
        RememberedQuality.resolve(youtube, const RememberedQuality("2160p", 0)),
        0,
      );
      // 只有这几档有画面：照常用
      var onlyHeavy = [
        LivePlayQuality(quality: "2160p", data: "itag:313", heavy: true),
        ...list(["仅音频"]),
      ];
      expect(PlayPrefs.videoIndexNear(onlyHeavy, 1), 0);
      // 电脑上按位置找和原来一样
      PlayPrefs.debugSkipHeavy = false;
      expect(PlayPrefs.videoIndexNear(youtube, 0), 0);
      expect(
        RememberedQuality.resolve(youtube, const RememberedQuality("720p60", 1)),
        1,
      );
    });

    test("YouTube 1080p 以上几档的合成地址：按分段流追帧；开了“使用HTTPS链接”也不改它", () {
      const edl =
          "edl://!new_stream;!no_clip;!no_chapters;%27%http://127.0.0.1:50/yta/3/v;"
          "!new_stream;!no_clip;!no_chapters;%27%http://127.0.0.1:50/yta/3/a";
      room.playUrls.value = [edl];
      room.currentLineIndex = 0;
      expect(room.debugPlayingSegmented, isTrue);
      room.playUrls.value = ["https://a.example/live/x.flv"];
      expect(room.debugPlayingSegmented, isFalse);
      expect(room.playAddress("http://a.example/x.flv"), "http://a.example/x.flv");
      settings.playerForceHttps.value = true;
      expect(room.playAddress("http://a.example/x.flv"), "https://a.example/x.flv");
      expect(room.playAddress(edl), edl);
    });

    test("按位置找一档：不落在只有声音的一档上", () {
      var twitch = list(["1080p60(源画)", "720p60", "仅音频"]);
      expect(PlayPrefs.videoIndexNear(twitch, 1), 1);
      expect(PlayPrefs.videoIndexNear(twitch, 2), 1);
      expect(PlayPrefs.videoIndexNear(twitch, 9), 1);
      expect(PlayPrefs.videoIndexNear(twitch, -3), 0);
      expect(PlayPrefs.videoIndexNear(list(["仅音频", "720p"]), 0), 1);
      expect(PlayPrefs.videoIndexNear(list(["仅音频"]), 0), 0);
      expect(PlayPrefs.videoIndexNear(const [], 0), -1);
    });

    test("记住上次：名字找不到时按位置，也不落在只有声音的一档上；自己选的仅音频按名字还找得到", () {
      var twitch = list(["1080p60(源画)", "仅音频"]);
      expect(
          RememberedQuality.resolve(twitch, const RememberedQuality("480p", 3)),
          0);
      expect(
          RememberedQuality.resolve(twitch, const RememberedQuality("仅音频", 5)),
          1);
    });

    test("进直播间：默认的中等在“源画 + 仅音频”的直播间播源画", () async {
      fake.list = list(["1080p60(源画)", "仅音频"]);
      settings.qualityLevel.value = 1;
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      room.liveStatus.value = true;
      room.getPlayQualites();
      await settle();
      expect(room.currentQuality, 0);
      expect(room.opened.single, startsWith("1080p60(源画)|"));
    });

    test("重连时原来那一档的名字没有了：按位置找，不落在只有声音的一档上", () async {
      fake.list = list(["1080p60(源画)", "720p60", "480p", "仅音频"]);
      await room.startPlaying(quality: 2);
      fake.list = list(["1080p60(源画)", "720p", "仅音频"]);
      room.stubRecover = false;
      room.fakePlayer.setPlaying(false);
      await room.recoverPlayback("直播断流了");
      expect(room.currentQuality, 1);
      expect(room.currentQualityInfo.value, "720p");
    });
  });

  group("出错时的提示", () {
    test("读清晰度出错：带上平台、直播源给的原因", () async {
      room.detail.value = await fake.getRoomDetail(roomId: "1");
      fake.listError = CoreError("快手：请求过快，快手暂时拒绝了游客请求，请稍后再试");
      room.getPlayQualites();
      await settle();
      expect(room.toasts, ["获取不到清晰度：快手：请求过快，快手暂时拒绝了游客请求，请稍后再试"]);
      // 别的错误不带原因
      room.toasts.clear();
      fake.listError = StateError("x");
      room.getPlayQualites();
      await settle();
      expect(room.toasts, ["获取不到清晰度"]);
      // 没有清晰度
      room.toasts.clear();
      fake.listError = null;
      fake.list = [];
      room.getPlayQualites();
      await settle();
      expect(room.toasts, ["获取不到清晰度"]);
    });

    test("状态码的错误用短句，不把核心库带的一大段英文放进提示", () async {
      const long = "This exception was thrown because the response has a status "
          "code of 403 and RequestOptions.validateStatus was configured to "
          "throw for this status code.\nRead more about status codes at ...";
      expect(
        LiveRoomController.failText("获取不到播放地址", CoreError(long, statusCode: 403)),
        "获取不到播放地址：没有访问权限(403)",
      );
      expect(LiveRoomController.failText("获取不到播放地址", CoreError("  ")), "获取不到播放地址");
      // 取地址时也一样
      await room.startPlaying(quality: 1);
      fake.failing.add("原画");
      fake.error = CoreError(long, statusCode: 404);
      await room.switchQualityManually(0);
      expect(room.toasts, ["获取不到播放地址：找不到要访问的内容(404)"]);
    });

    test("清晰度的名字换成界面语言：显示的、提示里的都换", () async {
      CoreText.lookup = (key) => const {"原画": "Source", "蓝光": "Blu-ray"}[key];
      addTearDown(() => CoreText.lookup = null);
      fake.list = [
        for (var name in const ["原画", "蓝光4M"])
          LivePlayQuality(quality: name, data: name),
      ];
      fake.served["原画"] = ("蓝光4M", null);
      await room.startPlaying(quality: 1);
      await room.switchQualityManually(0);
      // 记的名字还是平台给的原文，只有显示时才换
      expect(room.currentQualityInfo.value, "蓝光4M");
      expect(room.qualityLabel, "Blu-ray 4M");
      expect(room.toasts.single, contains("Blu-ray 4M"));
      expect(room.toasts.single, contains("Source"));
    });

    test("复制播放直链：还没有清晰度、平台报错时只提示", () async {
      room.liveStatus.value = true;
      room.copyPlayUrl();
      await settle();
      expect(room.toasts, ["获取不到播放地址"]);
      await room.startPlaying(quality: 0);
      fake.failing.add("原画");
      room.copyPlayUrl();
      await settle();
      expect(room.toasts, ["获取不到播放地址：平台说不行"]);
    });
  });

  group("底部的清晰度列表", () {
    Future<void> openSheet(WidgetTester tester) async {
      await tester.pumpWidget(
        const GetMaterialApp(home: Scaffold(body: SizedBox())),
      );
      room.showQualitySheet();
      await tester.pumpAndSettle();
    }

    testWidgets("平台给了别的一档：选的那一档注明没给，再点它重新取", (tester) async {
      fake.served["原画"] = ("高清", null);
      await tester.runAsync(() => room.startPlaying(quality: 0));
      await openSheet(tester);
      expect(find.text("平台没有提供这一档"), findsOneWidget);
      expect(find.text("正在播放"), findsOneWidget);
      await tester.tap(find.text("原画"));
      await tester.pumpAndSettle();
      await tester.runAsync(settle);
      expect(fake.calls, ["urls:原画"]);
      expect(room.currentQuality, 0);
    });

    testWidgets("平台给了别的一档：点正在播放的那一档，改选它", (tester) async {
      fake.served["原画"] = ("高清", null);
      await tester.runAsync(() => room.startPlaying(quality: 0));
      await openSheet(tester);
      await tester.tap(find.text("高清"));
      await tester.pumpAndSettle();
      await tester.runAsync(settle);
      expect(fake.calls, ["urls:高清"]);
      expect(room.currentQuality, 1);
      expect(room.qualityRowNote(0), isNull);
      expect(room.qualityRowNote(1), isNull);
    });

    testWidgets("刚进直播间没取到地址：再点选中的那一档重新取", (tester) async {
      await tester.runAsync(() async {
        room.detail.value = await fake.getRoomDetail(roomId: "1");
        room.liveStatus.value = true;
        fake.failing.addAll(["原画", "高清", "流畅"]);
        room.getPlayQualites();
        await settle();
      });
      expect(room.currentQuality, 1);
      fake.failing.clear();
      fake.calls.clear();
      await openSheet(tester);
      expect(find.text("平台没有提供这一档"), findsNothing);
      await tester.tap(find.text("高清"));
      await tester.pumpAndSettle();
      await tester.runAsync(settle);
      expect(fake.calls, ["urls:高清"]);
      expect(room.opened, ["高清|https://a/高清.flv"]);
      expect(room.qualityLabel, "高清");
    });
  });
}
