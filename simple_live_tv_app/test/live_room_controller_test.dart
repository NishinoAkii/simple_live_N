// 电视端直播间控制器：还没有地址（进直播间取地址失败、刚换了直播间）时，
// 断流、出错的重试不去打开播放器，也不会因线路序号 -1 越界而停在那里。
// 不注册控制器（不跑 onInit），不创建播放器。
//   flutter test --no-pub test/live_room_controller_test.dart
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_tv_app/app/sites.dart';
import 'package:simple_live_tv_app/modules/live_room/live_room_controller.dart';

/// 假的播放器：只记下调用了什么；[stopping] 不为空时停止要等它
class _FakePlayer implements Player {
  final calls = <Symbol>[];
  Completer<void>? stopping;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation.memberName);
    if (invocation.memberName == #stop && stopping != null) {
      return stopping!.future;
    }
    return Future<void>.value();
  }
}

/// 读信息一直不回的站点
class _PendingLive extends LiveSite {
  final rooms = <String>[];

  @override
  Future<LiveRoomDetail> getRoomDetail({required String roomId}) {
    rooms.add(roomId);
    return Completer<LiveRoomDetail>().future;
  }
}

/// 不建真的播放器、不弹界面的控制器
class _TestController extends LiveRoomController {
  _TestController(Site site) : super(pSite: site, pRoomId: "1");

  final fakePlayer = _FakePlayer();

  /// 不为空时初始化播放器要等它
  Completer<void>? initializing;

  @override
  Player get player => fakePlayer;

  @override
  Future<void> initializePlayer() =>
      initializing?.future ?? Future<void>.value();

  @override
  void setLoading(bool loading) => pageLoadding.value = loading;

  @override
  void toast(String text) {}

  @override
  void onRoomLoaded(LiveRoomDetail room) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  LiveRoomController create() => LiveRoomController(
        pSite: Site(
          id: "a",
          liveSite: LiveSite(),
          logo: "",
          name: "a",
          index: 0,
        ),
        pRoomId: "1",
      );

  test("没有线路时断流、出错：不重试，不越界", () async {
    var controller = create();
    expect(controller.playUrls, isEmpty);
    expect(controller.currentLineIndex, -1);
    controller.mediaEnd();
    controller.mediaError("error");
    controller.setPlayer();
    await pumpEventQueue();
    expect(controller.mediaErrorRetryCount, 0);
    expect(controller.recovering, isFalse);
    expect(controller.currentLineInfo.value, "");
  });

  test("线路序号越界时不播", () async {
    var controller = create();
    controller.playUrls.value = ["https://cdn.test/1"];
    controller.currentLineIndex = 3;
    controller.setPlayer();
    await pumpEventQueue();
    expect(controller.currentLineInfo.value, "");
  });

  Site site(String id, LiveSite live) =>
      Site(id: id, liveSite: live, logo: "", name: id, index: 0);

  test("等播放器初始化时换了直播间：不播上一个直播间的地址", () async {
    var controller = _TestController(site("a", LiveSite()));
    controller.playUrls.value = ["https://cdn.test/1"];
    controller.currentLineIndex = 0;
    controller.initializing = Completer<void>();
    controller.setPlayer();
    controller.beginRoom();
    controller.initializing!.complete();
    await pumpEventQueue();
    expect(controller.fakePlayer.calls, isNot(contains(#open)));

    // 没换直播间时照常播
    controller.playUrls.value = ["https://cdn.test/2"];
    controller.currentLineIndex = 0;
    controller.initializing = Completer<void>();
    controller.setPlayer();
    controller.initializing!.complete();
    await pumpEventQueue();
    expect(controller.fakePlayer.calls, contains(#open));
  });

  test("换直播间：等播放器停下时不显示上一个直播间的信息，也不显示未开播", () async {
    var controller = _TestController(site("a", LiveSite()));
    controller.detail.value = LiveRoomDetail(
      roomId: "1",
      title: "title 1",
      cover: "",
      userName: "user 1",
      userAvatar: "",
      online: 0,
      status: true,
      url: "",
    );
    controller.liveStatus.value = true;
    controller.fakePlayer.stopping = Completer<void>();
    var next = _PendingLive();
    controller.resetRoom(site("b", next), "2");
    expect(controller.detail.value, isNull);
    expect(controller.liveStatus.value, isFalse);
    // 页面上的未开播只在不加载时显示
    expect(controller.pageLoadding.value, isTrue);
    controller.fakePlayer.stopping!.complete();
    await pumpEventQueue();
    expect(next.rooms, ["2"]);
    expect(controller.pageLoadding.value, isTrue);
  });
}
