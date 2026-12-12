import 'dart:convert';
import 'dart:io';

import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/danmaku/douyu_gifts.dart';
import 'package:simple_live_core/src/danmaku/douyu_super_chat.dart';
import 'package:test/test.dart';

// 斗鱼的高能弹幕（SC）。全部离线：推送用 fixture，队列接口用 AccountFollowHttp.transport

const _dir = 'test/fixtures/gifts';

/// 高能弹幕的推送，按行（见 fixture 里的说明）：
/// 0-3 付费 10、30、50、100 元，4 开箱通知，5 voice_trlt 新增（STT，vrId 同 1），
/// 6 voice_trlt 新增（JSON，免费），7 移除，8 进房全量
List<String> pushes() => File(
  '$_dir/douyu_super_chats.txt',
).readAsLinesSync().where((e) => e.isNotEmpty && !e.startsWith('#')).toList();

/// 送礼和弹幕的实抓（douyu_gifts_test 用的那份）：7 是直接买的礼物，9 是弹幕
List<String> gifts() => File(
  '$_dir/douyu_messages.txt',
).readAsLinesSync().where((e) => e.isNotEmpty && !e.startsWith('#')).toList();

String queueText() => File('$_dir/douyu_voice_queue.json').readAsStringSync();

/// 包里的服务器时间（毫秒）
DateTime packetTime(String raw) =>
    DateTime.fromMillisecondsSinceEpoch(int.parse(douyuSttFields(raw)['now']!));

DateTime seconds(int value) =>
    DateTime.fromMillisecondsSinceEpoch(value * 1000);

LiveSuperChatMessage sc(LiveMessage message) =>
    message.data as LiveSuperChatMessage;

/// 没过期的登录 Cookie（编的，不是任何人的）
String cookie() {
  var claims = base64Url
      .encode(utf8.encode(jsonEncode({"exp": 4102444800})))
      .replaceAll("=", "");
  return "acf_uid=42; acf_ltkid=1; acf_stk=2; acf_jwt_token=a.$claims.b; "
      "acf_did=dev";
}

void main() {
  group('STT 按一层解析', () {
    test('值只反转义一次，// 和 @ 保持原样', () {
      var fields = douyuSttFields(
        'type@=x/txt@=看 https:@S@Sexample.com @AS/inner@=a@A=1@Sb@A=2@S/',
      );
      expect(fields['type'], 'x');
      expect(fields['txt'], '看 https://example.com @S');
      expect(douyuSttFields(fields['inner']!), {'a': '1', 'b': '2'});
      expect(douyuSttFields(''), isEmpty);
    });

    test('列表：每项再解一层；本身是一个包时只有一项', () {
      expect(douyuSttItems('a@A=1@Sb@A=2@S/a@A=3@S/'), ['a@=1/b@=2/', 'a@=3/']);
      expect(douyuSttItems('a@=1/b@=2/'), ['a@=1/b@=2/']);
      expect(douyuSttItems(''), isEmpty);
    });
  });

  group('颜色', () {
    test('danmucr 1 蓝、2 红、3 黄；没有时按档位价', () {
      expect(douyuSuperChatColors(1, 10000).bottom, '#2A60B2');
      expect(douyuSuperChatColors(2, 1000).bottom, '#E54D4D');
      expect(douyuSuperChatColors(3, 1000), (
        top: '#FFF1C5',
        bottom: '#E2B52B',
      ));
      expect(douyuSuperChatColors(null, 3000).bottom, '#2A60B2');
      expect(douyuSuperChatColors(0, 5000).bottom, '#E54D4D');
    });
  });

  group('高能 ID 去重', () {
    test('10 分钟内的不再出，重复的不续期', () {
      var t = Duration.zero;
      var ids = DouyuSuperChatIds(elapsed: () => t);
      expect(ids.add('a'), isTrue);
      expect(ids.add('a'), isFalse);
      t = const Duration(minutes: 9, seconds: 59);
      expect(ids.add('a'), isFalse);
      t = const Duration(minutes: 10);
      expect(ids.add('a'), isTrue);
      expect(ids.length, 1);
    });

    test('最多记 2048 个，满了丢最早的；换房间时清空', () {
      var ids = DouyuSuperChatIds(elapsed: () => Duration.zero);
      for (var i = 0; i < DouyuSuperChatIds.kMax; i++) {
        expect(ids.add('$i'), isTrue);
      }
      expect(ids.add('new'), isTrue);
      expect(ids.length, DouyuSuperChatIds.kMax);
      expect(ids.add('0'), isTrue);
      expect(ids.add('new'), isFalse);
      expect(ids.add('new', roomId: '2'), isTrue);
      expect(ids.length, 1);
      ids.clear();
      expect(ids.length, 0);
    });
  });

  group('弹幕连接', () {
    late DouyuDanmaku danmaku;
    late List<LiveMessage> out;

    setUp(() {
      DouyuRoomGifts.debugReset();
      DouyuPropGifts.debugReset();
      DouyuRoomEmotes.debugReset();
      danmaku = DouyuDanmaku()..roomId = '317422';
      out = [];
      danmaku.onMessage = out.add;
    });
    tearDown(() {
      DouyuRoomGifts.debugReset();
      DouyuPropGifts.debugReset();
      DouyuRoomEmotes.debugReset();
    });

    /// 逐个包送进去；[at] 是收到时的本机时间，默认为第一个包的服务器时间后 3 秒
    Future<List<LiveMessage>> decode(
      List<String> raws, {
      DateTime? at,
      bool oneFrame = false,
    }) async {
      var time = at ?? DateTime(2026, 12, 12, 20);
      if (at == null && raws.first.contains('/now@=')) {
        time = packetTime(raws.first).add(const Duration(seconds: 3));
      }
      danmaku.clock = () => time;
      if (oneFrame) {
        danmaku.decodeMessage([
          for (var raw in raws) ...danmaku.serializeDouyu(raw),
        ]);
      } else {
        for (var raw in raws) {
          danmaku.decodeMessage(danmaku.serializeDouyu(raw));
        }
      }
      // 礼物按顺序异步发出
      await Future.delayed(const Duration(milliseconds: 50));
      return out;
    }

    List<LiveSuperChatMessage> scs() =>
        out.where((e) => e.type == LiveMessageType.superChat).map(sc).toList();

    test('10、30、50、100 元：价格按分换成元，停留时间、颜色按档位', () async {
      var lines = pushes().take(4).toList();
      for (var raw in lines) {
        await decode([raw]);
      }
      var list = scs();
      expect(list.map((e) => e.price), [10, 30, 50, 100]);
      expect(list.map((e) => e.priceText), everyElement(isNull));
      expect(list.map((e) => e.endTime.difference(e.startTime).inSeconds), [
        30,
        60,
        120,
        300,
      ]);
      expect(list.map((e) => e.backgroundBottomColor), [
        '#2A60B2',
        '#2A60B2',
        '#E54D4D',
        '#E54D4D',
      ]);
      expect(list.map((e) => e.backgroundColor).toSet(), {
        '#EDF5FF',
        '#FFE7E4',
      });
      // 开始时间用包里的服务器时间
      for (var i = 0; i < 4; i++) {
        expect(list[i].startTime, packetTime(lines[i]));
      }
    });

    test('发送人、头像、身份、正文、ID', () async {
      var raw = pushes()[1];
      var message = (await decode([raw])).single;
      var card = sc(message);
      expect(card.userName, '用户B');
      expect(card.userId, '10002');
      expect(
        card.face,
        'https://apic.douyucdn.cn/upload/avatar/000/00/00/01_avatar_middle.jpg',
      );
      expect(card.message, '测试留言2');
      expect(card.id, '2100000000000000002');
      expect(message.type, LiveMessageType.superChat);
      expect(message.userId, '10002');
      expect(message.userName, '用户B');
      var badges = message.badges!;
      expect(badges.map((e) => e.kind), [
        LiveBadgeKind.vip,
        LiveBadgeKind.medal,
        LiveBadgeKind.level,
      ]);
      var medal = badges[1];
      expect(
        [medal.text, medal.level, medal.ownerRoomId],
        ['粉丝牌', 13, '317422'],
      );
      expect(badges[2].level, 32);
      // 第 1 行的头像是 avanew 路径
      await decode([pushes()[0]]);
      expect(
        scs().last.face,
        'https://apic.douyucdn.cn/upload/avanew/face/201702/15/17/'
        'ffffffffffffffffffffffffffff0001_middle.jpg',
      );
    });

    test('服务器时间晚于本机或早了 10 分钟以上时用本机时间', () {
      var msg = douyuSttFields(pushes()[0]);
      var server = packetTime(pushes()[0]);
      DateTime start(DateTime now) =>
          sc(parseDouyuVoiceDanmu(msg, roomId: '317422', now: now)!).startTime;
      var behind = server.subtract(const Duration(seconds: 5));
      expect(start(behind), behind);
      var ahead = server.add(const Duration(minutes: 11));
      expect(start(ahead), ahead);
      expect(start(server.add(const Duration(minutes: 9))), server);
    });

    test('开箱通知不出 SC，同一帧的礼物照常出', () async {
      DouyuRoomGifts.debugSet('317422', {
        '24478': const DouyuGiftInfo(name: '全力守护', price: 10),
      });
      danmaku.roomId = '9263298';
      await decode([pushes()[4]]);
      expect(out, isEmpty);
      danmaku.roomId = '317422';
      await decode([pushes()[4], gifts()[7]], oneFrame: true);
      expect(out.map((e) => e.type), [LiveMessageType.gift]);
      expect((out.single.data as LiveGiftMessage).giftName, '全力守护');
    });

    test('别的房间的不出', () async {
      var other = pushes()[0].replaceFirst('/rid@=317422/', '/rid@=999/');
      await decode([other]);
      expect(out, isEmpty);
    });

    test('comm_chatmsg 和 voice_trlt 送同一条：只出一张，用先到的', () async {
      var lines = pushes();
      await decode([lines[1], lines[5]]);
      expect(scs(), hasLength(1));
      expect(out.single.badges, isNotNull);

      out.clear();
      await danmaku.stop();
      danmaku.onMessage = out.add;
      await decode([lines[5], lines[1]]);
      var card = scs().single;
      // voice_trlt 的条目：没有身份，头像是完整地址
      expect(out.single.badges, isNull);
      expect(card.id, '2100000000000000002');
      expect(card.message, '测试留言2');
      expect(card.price, 30);
      expect(
        card.face,
        'https://apic.douyucdn.cn/upload/avatar_v3/202001/'
        'ffffffffffffffffffffffffffff0009_big.jpg',
      );
      expect(card.startTime, seconds(1768789162));
      expect(card.endTime, seconds(1768789222));
    });

    test('换房间、stop 后同一个 ID 可以再出；没有 ID 的不去重', () async {
      var lines = pushes();
      danmaku.roomId = '1';
      // voice_trlt 不带 rid：哪个房间都收
      await decode([lines[5]]);
      danmaku.roomId = '317422';
      await decode([lines[1], lines[1]]);
      expect(scs(), hasLength(2));

      await danmaku.stop();
      danmaku.onMessage = out.add;
      await decode([lines[1]]);
      expect(scs(), hasLength(3));

      out.clear();
      var noId = lines[0].replaceFirst(RegExp(r'^vrid@=\d+/'), '');
      await decode([noId, noId]);
      expect(scs(), hasLength(2));
      expect(scs().first.id, isNull);
    });

    test('voice_trlt 的 JSON 条目：免费高能写“免费”，头像补全，正文的 // 和 @ 不变', () async {
      await decode([pushes()[6]]);
      var card = scs().single;
      expect(card.price, 0);
      expect(card.priceText, '免费');
      expect(card.userName, '用户T');
      expect(card.userId, '10020');
      expect(
        card.face,
        'https://apic.douyucdn.cn/upload/avatar_v3/202001/'
        'ffffffffffffffffffffffffffff0020_middle.jpg',
      );
      expect(card.message, '看 https://example.com/a @主播');
      expect(card.startTime, seconds(1797057400));
      expect(card.endTime, seconds(1797057520));
      // 档位价 50 元：红色
      expect(card.backgroundBottomColor, '#E54D4D');
    });

    test('voice_trlt 的移除、进房全量不出卡', () async {
      var lines = pushes();
      await decode([lines[7], lines[8]]);
      expect(out, isEmpty);
    });

    test('一帧里有高能、弹幕、礼物：三样都解出来', () async {
      var lines = pushes();
      await decode([lines[0], gifts()[9], gifts()[7]], oneFrame: true);
      expect(out.map((e) => e.type).toSet(), {
        LiveMessageType.superChat,
        LiveMessageType.chat,
        LiveMessageType.gift,
      });
      expect(out, hasLength(3));
      expect(sc(out.first).price, 10);
    });
  });

  group('解析', () {
    var now = DateTime(2026, 12, 12, 20);

    test('免费高能和不算高能的：实付 0、档位价大于 0 是免费；都是 0 的不要', () {
      var msg = douyuSttFields(pushes()[0]);
      LiveMessage? parse(Map<String, String> m) =>
          parseDouyuVoiceDanmu(m, roomId: '317422', now: now);
      var free = sc(parse({...msg, 'crealPrice': '0'})!);
      expect([free.price, free.priceText], [0, '免费']);
      expect(parse({...msg, 'crealPrice': '0', 'cprice': '0'}), isNull);
      expect(parse({...msg, 'crealPrice': '', 'cprice': ''}), isNull);
      // 没有实付时用档位价
      expect(sc(parse({...msg, 'crealPrice': ''})!).price, 10);
      // 没有停留时间时 60 秒
      var card = sc(parse({...msg, 'cet': ''})!);
      expect(card.endTime.difference(card.startTime).inSeconds, 60);
      expect(parse({...msg, 'btype': 'pandora'}), isNull);
      // 没有正文
      expect(parse({...msg, 'chatmsg': 'nn@=x/txt@= /'}), isNull);
    });

    test('配对标识：付费的是“斗鱼:送礼人:实付分”，免费的、没有送礼人的没有', () {
      var msg = douyuSttFields(pushes()[0]);
      LiveSuperChatMessage card(Map<String, String> m) =>
          sc(parseDouyuVoiceDanmu(m, roomId: '317422', now: now)!);
      var paid = card({...msg, 'uid': '42', 'crealPrice': '3000'});
      expect(paid.giftKey, 'douyu:42:3000');
      expect(paid.giftKey, douyuPaidKey('42', 3000));
      expect(card({...msg, 'uid': '42', 'crealPrice': '0'}).giftKey, isNull);
      var item = parseDouyuVoiceItem({
        'vrId': '1',
        'uid': 7,
        'content': 'x',
        'price': 1000,
        'realPrice': 1000,
      }, now: now)!;
      expect(item.giftKey, 'douyu:7:1000');
      expect(douyuPaidKey(null, 1000), isNull);
      expect(douyuPaidKey('0', 1000), isNull);
      expect(douyuPaidKey('7', 0), isNull);
    });

    test('条目：语音没有正文时写“（语音弹幕）”；没有时间时用收到的时间', () {
      var card = parseDouyuVoiceItem({
        'vrId': '1',
        'un': '',
        'content': '',
        'isVoc': '1',
        'price': 1000,
        'realPrice': 1000,
        'stime': 30,
      }, now: now)!;
      expect(card.message, '（语音弹幕）');
      expect(card.userName, '神秘人');
      expect(card.startTime, now);
      expect(card.endTime, now.add(const Duration(seconds: 30)));
      expect(
        parseDouyuVoiceItem({'content': '', 'price': 1000}, now: now),
        isNull,
      );
    });

    test('进房的队列：坏的项跳过，开始时间是截止时间减去停留时间', () {
      var list = parseDouyuVoiceQueue(json.decode(queueText()), now: now);
      expect(list, hasLength(2));
      var paid = list[0];
      expect(paid.id, '2100000000000000002');
      expect([paid.price, paid.priceText], [30, null]);
      expect(paid.userName, '用户B');
      expect(paid.userId, '10002');
      expect(paid.face, endsWith('ffffffffffffffffffffffffffff0009_big.jpg'));
      expect(paid.startTime, seconds(1768789222 - 60));
      expect(paid.endTime, seconds(1768789222));
      var free = list[1];
      expect([free.price, free.priceText], [0, '免费']);
      expect(free.face, '');
      expect(free.userId, isNull);
      expect(free.endTime.difference(free.startTime).inSeconds, 120);
      // 只给 data 也行；空的、不是 JSON 的为空
      var data = json.decode(queueText())['data'];
      expect(parseDouyuVoiceQueue(data, now: now), hasLength(2));
      expect(parseDouyuVoiceQueue('', now: now), isEmpty);
      expect(parseDouyuVoiceQueue({'error': 0, 'data': ''}, now: now), isEmpty);
      expect(parseDouyuVoiceQueue('[oops', now: now), isEmpty);
      // 同一个 ID 只留一次
      expect(parseDouyuVoiceQueue([data[0], data[0]], now: now), hasLength(1));
    });
  });

  group('进房时读队列', () {
    late List<({Uri url, Map<String, String> headers})> requests;
    late List<Object> responses;
    late DouyuSite site;

    setUp(() {
      requests = [];
      responses = [];
      AccountFollowHttp.transport =
          (channel, method, url, headers, body) async {
            expect(method, 'GET');
            requests.add((url: url, headers: headers));
            var next = responses.removeAt(0);
            if (next case (int code, String text)) {
              return AccountFollowHttpResponse(code, text);
            }
            throw next;
          };
      site = DouyuSite()..cookie = cookie();
      CoreLog.enableLog = false;
    });
    tearDown(() {
      AccountFollowHttp.transport = null;
      CoreLog.enableLog = true;
    });

    test('没登录：不发请求', () async {
      site.cookie = '';
      expect(await site.getSuperChatMessage(roomId: '317422'), isEmpty);
      site.cookie = 'dy_did=abc';
      expect(await site.getSuperChatMessage(roomId: '317422'), isEmpty);
      expect(requests, isEmpty);
    });

    test('登录：带 Cookie、房间号、Referer，解析出队列', () async {
      responses.add((200, queueText()));
      var list = await site.getSuperChatMessage(roomId: '317422');
      expect(list.map((e) => e.id), [
        '2100000000000000002',
        '2100000000000000020',
      ]);
      var request = requests.single;
      expect(
        '${request.url}',
        'https://www.douyu.com/japi/revenuenc/web/voiceDanmu/play/queryQueue'
            '?rid=317422',
      );
      expect(request.headers['Cookie'], site.cookie);
      expect(request.headers['Referer'], 'https://www.douyu.com/317422');
      expect(request.headers['X-Requested-With'], 'XMLHttpRequest');
    });

    test('系统繁忙、被拒绝、不是 JSON、网络出错：都返回空，不抛出', () async {
      responses
        ..add((200, '{"error":-1,"msg":"系统繁忙","data":""}'))
        ..add((403, ''))
        ..add((200, '<html></html>'))
        ..add(AccountFollowNetworkError('offline'));
      for (var i = 0; i < 4; i++) {
        expect(await site.getSuperChatMessage(roomId: '317422'), isEmpty);
      }
      expect(requests, hasLength(4));
    });

    test('Cookie 过期：先续期再读', () async {
      var claims = base64Url
          .encode(utf8.encode(jsonEncode({"exp": 1})))
          .replaceAll("=", "");
      site.cookie = 'acf_uid=42; acf_jwt_token=a.$claims.b';
      var renewed = 0;
      site.onCookieExpired = () async {
        renewed++;
        site.cookie = cookie();
        return site.cookie;
      };
      responses.add((200, '{"error":0,"data":[]}'));
      expect(await site.getSuperChatMessage(roomId: '1'), isEmpty);
      expect(renewed, 1);
      expect(requests.single.headers['Cookie'], cookie());
    });
  });
}
