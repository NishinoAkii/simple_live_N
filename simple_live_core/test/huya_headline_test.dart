import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/danmaku/huya_gifts.dart';
import 'package:simple_live_core/src/danmaku/huya_headline.dart';
import 'package:simple_live_core/src/model/tars/huya_gift.dart';
import 'package:simple_live_core/src/model/tars/huya_headline.dart';
import 'package:tars_dart/tars/codec/tars_input_stream.dart';
import 'package:tars_dart/tars/codec/tars_output_stream.dart';
import 'package:tars_dart/tars/codec/tars_struct.dart';
import 'package:tars_dart/tars/net/base_tars_http.dart';
import 'package:tars_dart/tars/tup/const.dart';
import 'package:tars_dart/tars/tup/tars_uni_packet.dart';
import 'package:test/test.dart';

// 虎牙上头条当作 SC。全部离线：接口换成假的，推送是手写的帧。
// fixture 是 2026-12-12 房间 1995 的 getHeadLineMessageBoard 原始返回（页大小 50），
// 昵称、头像、观众 uid 已等长替换

const _pid = 2272316519;

Uint8List fixture() =>
    File('test/fixtures/huya/headline_board_1995.bin').readAsBytesSync();

HuyaGetMessageBoardRsp decodeFixture() {
  var rsp = BaseTarsHttp("https://wup.huya.com", "wupui").tupResponseDecode(
    "getHeadLineMessageBoard",
    fixture(),
    HuyaGetMessageBoardRsp(),
  );
  expect(rsp.code, 0);
  return rsp.response!;
}

/// 一条手写的上头条
HuyaMessageBoardInfo info(
  int id, {
  int uid = 7,
  String nick = "观众",
  String content = "留言",
  int cost = 66,
  int costPay = 6600,
  int total = 1200,
  int countDown = 600,
  int level = 3,
  int expire = 1797058114,
  int item = 20501,
  String offset = "",
}) => HuyaMessageBoardInfo()
  ..tMessageUser = (HuyaMessageUser()
    ..lUid = uid
    ..sNick = nick
    ..sAvatar = "http://huyaimg.msstatic.com/avatar/$uid.jpg")
  ..sContent = content
  ..iCost = cost
  ..iCostPay = costPay
  ..iTotalSec = total
  ..iCountDown = countDown
  ..iLevel = level
  ..lMessageId = id
  ..sOffset = offset
  ..mExt = {
    "count": "1",
    if (item > 0) "iItemType": "$item",
    if (expire > 0) "lExpireTime": "$expire",
    "lPid": "$_pid",
  }
  ..tTarUser = (HuyaMessageUser()..lUid = _pid);

HuyaMessageBoardPanel panel(List<HuyaMessageBoardInfo> list, {int state = 1}) =>
    HuyaMessageBoardPanel()
      ..vGameEventMessageBoardInfo = list
      ..iPanelState = state;

/// 推送里的面板：结构的字段，不带结构的开始、结束标记
Uint8List panelBytes(HuyaMessageBoardPanel p) {
  var os = TarsOutputStream();
  p.writeTo(os);
  return os.toUint8List();
}

/// 服务器推送的一帧（命令 7），来自 [group] 消息组
List<int> frame7(int uri, List<int> msg, {String group = "live:$_pid"}) {
  var push = TarsOutputStream()
    ..write(5, 0)
    ..write(uri, 1)
    ..write(Uint8List.fromList(msg), 2)
    ..write(0, 3)
    ..write(group, 4);
  return (TarsOutputStream()
        ..write(7, 0)
        ..write(push.toUint8List(), 1))
      .toUint8List();
}

/// 新版推送的一帧（命令 22）
List<int> frame22(int uri, List<int> msg) {
  var push = HuyaWSPushMessageV2()
    ..sGroupId = "live:$_pid"
    ..vMsgItem = [
      HuyaWSMsgItem()
        ..lUri = uri
        ..sMsg = Uint8List.fromList(msg),
    ];
  var body = TarsOutputStream();
  push.writeTo(body);
  return (TarsOutputStream()
        ..write(22, 0)
        ..write(body.toUint8List(), 1))
      .toUint8List();
}

/// 一条聊天（HYMessage：tag 0 发送人、tag 3 内容、tag 20 消息 id）
List<int> chat(String content, String id) {
  var os = TarsOutputStream();
  os.writeHead(TarsStructType.STRUCT_BEGIN.index, 0);
  os.write(10001, 0);
  os.write("观众", 2);
  os.writeHead(TarsStructType.STRUCT_END.index, 0);
  os.write(content, 3);
  os.write(id, 20);
  return os.toUint8List();
}

/// 假的 wup 入口：记下请求，按 [reply] 回复
class FakeBoard implements HttpClientAdapter {
  FakeBoard(this.reply);

  /// 第几次请求（从 0 开始）、请求 → 回复的字节；抛异常时当作出错
  Uint8List Function(int index, HuyaGetMessageBoardReq req) reply;
  final calls = <(String, String, HuyaGetMessageBoardReq)>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    var bytes = requestStream == null
        ? <int>[]
        : await requestStream.expand((e) => e).toList();
    var packet = TarsUniPacket()..decode(Uint8List.fromList(bytes));
    var req = packet.get<HuyaGetMessageBoardReq>(
      "tReq",
      HuyaGetMessageBoardReq(),
    );
    calls.add((packet.servantName, packet.funcName, req));
    return ResponseBody.fromBytes(reply(calls.length - 1, req), 200);
  }

  @override
  void close({bool force = false}) {}
}

/// 编一个返回
Uint8List encodeRsp(List<HuyaMessageBoardInfo> list) {
  var packet = TarsUniPacket()
    ..setTarsVersion(Const.PACKET_TYPE_TUP3)
    ..setTarsPacketType(Const.PACKET_TYPE_TARSNORMAL)
    ..servantName = "wupui"
    ..funcName = "getHeadLineMessageBoard"
    ..put("tRsp", HuyaGetMessageBoardRsp()..tMessageBoardPanel = panel(list));
  return packet.encode();
}

/// 手动触发的定时器（记下要等多久）
class ManualTimers {
  final delays = <Duration>[];
  final _callbacks = <void Function()>[];

  Timer create(Duration delay, void Function() callback) {
    delays.add(delay);
    _callbacks.add(callback);
    return _NoopTimer();
  }

  /// 触发最后一个，等它的异步部分跑完
  Future<void> fireLast() async {
    _callbacks.removeLast()();
    await Future.delayed(const Duration(milliseconds: 20));
  }

  int get pending => _callbacks.length;
}

class _NoopTimer implements Timer {
  @override
  void cancel() {}

  @override
  bool get isActive => true;

  @override
  int get tick => 0;
}

void main() {
  group('Tars 的 BYTE 是有符号的', () {
    test('-1 写成 BYTE 再读回来是 -1，边界值不变', () {
      for (var n in [-1, -128, 127, 0, 200, -200, 70000]) {
        var os = TarsOutputStream()..write(n, 3);
        var read = TarsInputStream(os.toUint8List()).read(0, 3, false);
        expect(read, n, reason: '$n');
      }
    });
  });

  group('接口返回（fixture）', () {
    test('解出 16 条；tag 13 读成 -1', () {
      var rsp = decodeFixture();
      var list = rsp.tMessageBoardPanel.vGameEventMessageBoardInfo;
      expect(list, hasLength(16));
      expect(rsp.tMessageBoardPanel.iPanelState, 1);
      var first = list.first;
      expect(first.lMessageId, 3663623);
      expect(first.sContent, "恭喜！恭喜！");
      expect(first.iCost, 5000);
      expect(first.iCostPay, 500000);
      expect(first.iTotalSec, 14400);
      expect(first.iCountDown, 6916);
      expect(first.iLevel, 5);
      expect(first.mExt["lExpireTime"], "1797064407");
      expect(first.mExt["iItemType"], "22823");
      expect(first.tTarUser.lUid, _pid);
      expect(list.map((e) => e.iUnknown13).toSet(), {-1});
    });

    test('第一条：id、价格、起止时间、颜色、道具标识', () {
      var scs = huyaHeadlineSuperChats(
        decodeFixture().tMessageBoardPanel,
        _pid,
      );
      expect(scs, hasLength(16));
      var sc = scs.first;
      expect(sc.id, "huya:$_pid:3663623");
      expect(sc.price, 5000);
      expect(sc.priceText, isNull);
      expect(sc.endTime, DateTime.fromMillisecondsSinceEpoch(1797064407000));
      expect(
        sc.startTime,
        DateTime.fromMillisecondsSinceEpoch((1797064407 - 14400) * 1000),
      );
      expect(sc.backgroundColor, "#F4CCA5");
      expect(sc.backgroundBottomColor, "#983B0D");
      expect(sc.userId, "1000000000001");
      expect(sc.userName, startsWith("观众1"));
      expect(
        sc.face,
        startsWith("https://huyaimg.msstatic.com/avatar/fixture/"),
      );
      expect(sc.giftKey, "huya:$_pid:1000000000001:22823");
      // 1314 元 4 档、99 元和 66 元 3 档
      expect(scs.map((e) => e.price).toSet(), {5000, 1314, 99, 66});
      var low = scs.last;
      expect(low.price, 66);
      expect(low.backgroundColor, "#B8CAFF");
      expect(low.backgroundBottomColor, "#3360FF");
      expect(
        low.endTime.difference(low.startTime),
        const Duration(minutes: 20),
      );
    });

    test('读接口：按开始时间从新到旧排，请求带主播 uid、页大小 50', () async {
      var site = HuyaSite()..debugSetPresenter("1995", _pid);
      var fake = FakeBoard((_, _) => fixture());
      site.headlineBoard.client.dio.httpClientAdapter = fake;
      var scs = await site.getSuperChatMessage(roomId: "1995");
      expect(scs, hasLength(16));
      for (var i = 1; i < scs.length; i++) {
        expect(
          scs[i - 1].startTime.isBefore(scs[i].startTime),
          isFalse,
          reason: '$i',
        );
      }
      expect(fake.calls, hasLength(1));
      var (servant, func, req) = fake.calls.single;
      expect(servant, "wupui");
      expect(func, "getHeadLineMessageBoard");
      expect(req.lPid, _pid);
      expect(req.iPageSize, 50);
      expect(req.sOffset, "");
      expect(req.tId.sHuYaUA, "webh5&0.1.0&websocket");
      expect(req.tId.sCookie, "");
    });
  });

  group('字段', () {
    test('昵称、内容的 HTML 实体，头像换成 https', () {
      var sc = huyaHeadlineSuperChat(
        info(1, nick: "A&amp;B", content: "&lt;3 &#39;好&#39; [大笑]"),
        _pid,
      )!;
      expect(sc.userName, "A&B");
      expect(sc.message, "<3 '好' [大笑]");
      expect(sc.face, "https://huyaimg.msstatic.com/avatar/7.jpg");
      expect(sc.emotes?.single.text, "[大笑]");
    });

    test('没有 lExpireTime 时用现在加倒计时；没有实付时用档位价；1 档用 2 档的颜色', () {
      var now = DateTime(2026, 12, 12, 14);
      var sc = huyaHeadlineSuperChat(
        info(
          2,
          expire: 0,
          costPay: 0,
          cost: 1,
          level: 1,
          total: 60,
          countDown: 30,
        ),
        _pid,
        now: now,
      )!;
      expect(sc.endTime, now.add(const Duration(seconds: 30)));
      expect(sc.startTime, now.subtract(const Duration(seconds: 30)));
      expect(sc.price, 1);
      expect(sc.backgroundColor, "#B9DDF2");
      expect(sc.backgroundBottomColor, "#2789C0");
    });

    test('没有 id 的不要；没有道具时没有道具标识', () {
      expect(huyaHeadlineSuperChat(info(0), _pid), isNull);
      expect(huyaHeadlineSuperChat(info(3, item: 0), _pid)!.giftKey, isNull);
    });

    test('道具礼物和上头条的标识一样', () {
      var packet = HuyaSendItemPacket()
        ..iItemType = 20501
        ..iItemCount = 1
        ..lPresenterUid = _pid
        ..lSenderUid = 7
        ..sSenderNick = "观众"
        ..lPayTotal = 6600;
      var gift = parseHuyaGift(packet)!;
      expect(gift.itemKey, huyaHeadlineSuperChat(info(4), _pid)!.giftKey);
      // 换了用户 ID 也还在
      expect(gift.withUserId(8).itemKey, gift.itemKey);
    });
  });

  group('翻页', () {
    List<HuyaMessageBoardInfo> page(int from, int count) => [
      for (var i = from; i < from + count; i++) info(i, offset: "o$i"),
    ];

    test('一页正好 50 条时接着读，最多 3 页', () async {
      var board = HuyaHeadlineBoard();
      var fake = FakeBoard((index, _) => encodeRsp(page(index * 50 + 1, 50)));
      board.client.dio.httpClientAdapter = fake;
      var scs = await board.fetch(_pid);
      expect(scs, hasLength(150));
      expect(fake.calls.map((e) => e.$3.sOffset), ["", "o50", "o100"]);
    });

    test('不满一页就停；页之间重复的只留一条', () async {
      var board = HuyaHeadlineBoard();
      var fake = FakeBoard(
        (index, _) => encodeRsp(
          index == 0 ? page(1, 50) : [...page(50, 1), ...page(51, 3)],
        ),
      );
      board.client.dio.httpClientAdapter = fake;
      var scs = await board.fetch(_pid);
      expect(fake.calls, hasLength(2));
      expect(scs, hasLength(53));
    });

    test('出错时返回空列表，不抛异常', () async {
      var site = HuyaSite()..debugSetPresenter("1995", _pid);
      site.headlineBoard.client.dio.httpClientAdapter = FakeBoard(
        (_, _) => throw StateError("offline"),
      );
      expect(await site.getSuperChatMessage(roomId: "1995"), isEmpty);
    });
  });

  group('推送', () {
    late HuyaSite site;
    late HuyaDanmaku danmaku;
    late ManualTimers timers;
    late List<LiveMessage> out;
    late FakeBoard fake;
    var now = DateTime(2026, 12, 12, 14);

    setUp(() {
      site = HuyaSite();
      fake = FakeBoard((_, _) => fixture());
      site.headlineBoard.client.dio.httpClientAdapter = fake;
      timers = ManualTimers();
      out = [];
      danmaku = HuyaDanmaku(site: site)
        ..debugHeadlineClock = (() => now)
        ..debugHeadlineTimer = timers.create
        ..onMessage = out.add;
      danmaku.debugSetArgs(
        HuyaDanmakuArgs(
          ayyuid: 1,
          topSid: _pid,
          subSid: _pid,
          presenterUid: _pid,
        ),
      );
    });

    List<LiveSuperChatMessage> superChats() => [
      for (var m in out)
        if (m.type == LiveMessageType.superChat) m.data as LiveSuperChatMessage,
    ];

    test('命令 7 和命令 22 的 2001314 各发出一条 SC', () {
      danmaku.decodeMessage(
        frame7(kHuyaHeadlineUri, panelBytes(panel([info(11)]))),
      );
      danmaku.decodeMessage(
        frame22(kHuyaHeadlineUri, panelBytes(panel([info(12)]))),
      );
      expect(superChats().map((e) => e.id), ["huya:$_pid:11", "huya:$_pid:12"]);
      expect(out.first.userId, "7");
      expect(out.first.message, "留言");
    });

    test('同一条接口和推送各来一次，只发一次', () async {
      // 推送里是 fixture 的第一条，之后重读到的 16 条里也有它
      var first =
          decodeFixture().tMessageBoardPanel.vGameEventMessageBoardInfo.first;
      danmaku.decodeMessage(
        frame7(kHuyaHeadlineUri, panelBytes(panel([first]))),
      );
      expect(superChats(), hasLength(1));
      expect(timers.delays, [const Duration(milliseconds: 1500)]);
      await timers.fireLast();
      expect(fake.calls, hasLength(1));
      var ids = superChats().map((e) => e.id).toList();
      expect(ids, hasLength(16));
      expect(ids.toSet(), hasLength(16));
      // 同一条再推一次也不发
      danmaku.decodeMessage(
        frame7(kHuyaHeadlineUri, panelBytes(panel([first]))),
      );
      expect(superChats(), hasLength(16));
    });

    test('空面板什么也不发、不报错，只排一次重读', () {
      danmaku.decodeMessage(
        frame7(kHuyaHeadlineUri, panelBytes(panel([], state: 0))),
      );
      danmaku.decodeMessage(frame7(kHuyaHeadlineUri, const []));
      expect(out, isEmpty);
      expect(timers.pending, 1);
    });

    test('解析不了的推送只跳过', () {
      danmaku.decodeMessage(frame7(kHuyaHeadlineUri, [1, 2, 3, 0xff]));
      expect(out, isEmpty);
    });

    test('聊天带“来自…上头条”后缀时排一次重读，聊天照常显示', () {
      danmaku.decodeMessage(
        frame7(1400, chat("加油（来自10元上头条）", "c1"), group: ""),
      );
      danmaku.decodeMessage(frame7(1400, chat("普通弹幕", "c2"), group: ""));
      expect(out.where((e) => e.type == LiveMessageType.chat), hasLength(2));
      expect(timers.pending, 1);
    });

    test('停止后不再重读', () async {
      danmaku.decodeMessage(
        frame7(kHuyaHeadlineUri, panelBytes(panel([info(13)]))),
      );
      await danmaku.stop();
      await timers.fireLast();
      expect(fake.calls, isEmpty);
    });
  });

  group('重读的节奏', () {
    late DateTime now;
    late ManualTimers timers;
    late int fetches;
    late List<int> results;
    late HuyaHeadlineRefresher refresher;
    var fail = false;

    setUp(() {
      now = DateTime(2026, 12, 12, 14);
      timers = ManualTimers();
      fetches = 0;
      results = [];
      fail = false;
      refresher = HuyaHeadlineRefresher(
        fetch: () async {
          fetches++;
          if (fail) {
            throw StateError("offline");
          }
          return [huyaHeadlineSuperChat(info(fetches), _pid)!];
        },
        onResult: (list) => results.add(list.length),
        clock: () => now,
        timer: timers.create,
      );
    });

    test('1.5 秒内来几次只读一次；离上次不到 10 秒时等到满 10 秒', () async {
      refresher.schedule();
      refresher.schedule();
      refresher.schedule();
      expect(timers.delays, [const Duration(milliseconds: 1500)]);
      await timers.fireLast();
      expect(fetches, 1);
      expect(results, [1]);

      now = now.add(const Duration(seconds: 3));
      refresher.schedule();
      expect(timers.delays.last, const Duration(seconds: 7));
      await timers.fireLast();
      expect(fetches, 2);

      now = now.add(const Duration(seconds: 30));
      refresher.schedule();
      expect(timers.delays.last, const Duration(milliseconds: 1500));
    });

    test('读失败不抛异常，之后照常能排', () async {
      fail = true;
      refresher.schedule();
      await timers.fireLast();
      expect(fetches, 1);
      expect(results, isEmpty);
      fail = false;
      now = now.add(const Duration(seconds: 20));
      refresher.schedule();
      await timers.fireLast();
      expect(results, [1]);
    });

    test('关掉后不再读', () async {
      refresher.schedule();
      refresher.close();
      await timers.fireLast();
      refresher.schedule();
      expect(fetches, 0);
      expect(timers.pending, 0);
    });
  });
}
