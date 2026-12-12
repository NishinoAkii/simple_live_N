import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:test/test.dart';

// 抖音的登录 Cookie 送到哪些请求：直播间接口（清晰度列表和地址都取自它的
// stream_url）带登录，失败时照游客再请求一次；reflow（webcast.amemv.com）
// 不带登录；交给播放器的地址不带请求头。
// 「播放时使用登录账号」（PlayLogin.enabled）关闭时，取清晰度和地址的请求
// 和游客的一样，只带内置的匿名 ttwid；弹幕、榜单照常带登录。
//
// 全部离线：HttpClient 换成假的，返回内容是照真实接口的结构拼的，
// Cookie 是占位符，地址来自 fixtures/douyin_stream_url_4tier.json

/// 一次请求：地址、方法、带的 Cookie 和全部请求头
class DouyinCall {
  final Uri url;
  final String method;
  final String cookie;
  final Map<String, dynamic> headers;
  DouyinCall(this.url, this.method, this.cookie, this.headers);

  @override
  String toString() => "$method ${url.host}${url.path} [$cookie]";
}

/// 假的抖音：记下每个请求，[reply] 返回 null 时回 500
class FakeDouyin implements HttpClientAdapter {
  final calls = <DouyinCall>[];
  final dynamic Function(DouyinCall call) reply;
  FakeDouyin(this.reply);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    var cookie = "";
    options.headers.forEach((key, value) {
      if (key.toLowerCase() == "cookie") cookie = "$value";
    });
    var call = DouyinCall(
      options.uri,
      options.method,
      cookie,
      Map<String, dynamic>.from(options.headers),
    );
    calls.add(call);
    var body = reply(call);
    if (body == null) {
      return ResponseBody.fromString("", 500);
    }
    var json = body is! String;
    return ResponseBody.fromString(
      json ? jsonEncode(body) : body,
      200,
      headers: {
        Headers.contentTypeHeader: [
          json ? Headers.jsonContentType : "text/html; charset=utf-8",
        ],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  CoreLog.enableLog = false;

  // 占位的登录 Cookie（不是真的）
  const login = "sessionid=test-session; ttwid=test-ttwid";
  const webRid = "100000000001";
  const roomId = "7000000000000000001";
  const enterPath = "/webcast/room/web/enter/";
  const reflowPath = "/webcast/room/reflow/info/";

  Map stream4() => json.decode(
    File('test/fixtures/douyin_stream_url_4tier.json').readAsStringSync(),
  );

  /// 游客的 stream_url：去掉最高一档，和登录的那份区分开
  Map guestStream() {
    var data = stream4();
    var qualities =
        data['live_core_sdk_data']['pull_data']['options']['qualities'] as List;
    qualities.removeWhere((e) => e['name'] == '蓝光');
    return data;
  }

  Map room(Map streamUrl) => {
    'id_str': roomId,
    'status': 2,
    'title': 'title',
    'cover': {
      'url_list': ['https://p3.douyinpic.com/cover.jpg'],
    },
    'owner': {
      'nickname': 'anchor',
      'avatar_thumb': {
        'url_list': ['https://p3.douyinpic.com/avatar.jpg'],
      },
      'id_str': '1',
      'sec_uid': 'sec',
      'web_rid': webRid,
    },
    'room_view_stats': {'display_value': 10},
    'stream_url': streamUrl,
  };

  Map enter(Map streamUrl) => {
    'status_code': 0,
    'data': {
      'data': [room(streamUrl)],
      'user': {
        'nickname': 'anchor',
        'avatar_thumb': {
          'url_list': ['https://p3.douyinpic.com/avatar.jpg'],
        },
      },
      'partition_road_map': {},
    },
  };

  Map reflow(Map streamUrl) => {
    'status_code': 0,
    'data': {'room': room(streamUrl)},
  };

  late HttpClientAdapter original;
  setUp(() => original = HttpClient.instance.dio.httpClientAdapter);
  tearDown(() => HttpClient.instance.dio.httpClientAdapter = original);

  FakeDouyin fake(dynamic Function(DouyinCall call) reply) {
    var adapter = FakeDouyin(reply);
    HttpClient.instance.dio.httpClientAdapter = adapter;
    return adapter;
  }

  /// 登录 Cookie 只发给 live.douyin.com
  void loginStaysOnDouyin(FakeDouyin adapter) {
    for (var call in adapter.calls) {
      if (call.cookie.contains('test-session')) {
        expect(call.url.host, 'live.douyin.com', reason: '$call');
      }
    }
  }

  /// 有画面的几档的名字（仅音频在 douyin_quality_test 里测）
  Future<List<String>> namesOf(DouyinSite site, LiveRoomDetail detail) async =>
      [
        for (var q in await site.getPlayQualites(detail: detail))
          if (!q.audioOnly) q.quality,
      ];

  group('webRid', () {
    test('logged in: enter API carries the login, '
        'qualities and addresses come from that answer', () async {
      var site = DouyinSite()..cookie = login;
      var adapter = fake(
        (call) => call.url.path == enterPath
            ? enter(call.cookie == login ? stream4() : guestStream())
            : null,
      );
      var detail = await site.getRoomDetail(roomId: webRid);
      expect(adapter.calls.map((e) => '${e.url.path} ${e.cookie}'), [
        '$enterPath $login',
      ]);
      expect(await namesOf(site, detail), ['蓝光', '超清', '高清', '标清']);
      var qualities = await site.getPlayQualites(detail: detail);
      var play = await site.getPlayUrls(
        detail: detail,
        quality: qualities.first,
      );
      // 地址交给播放器时不带请求头，也不含登录信息
      expect(play.headers, isNull);
      expect(play.urls, isNotEmpty);
      for (var url in play.urls) {
        expect(url, isNot(contains('test-session')));
      }
      loginStaysOnDouyin(adapter);
    });

    test('no login: one enter request with the built-in ttwid', () async {
      var site = DouyinSite();
      var adapter = fake(
        (call) => call.url.path == enterPath ? enter(guestStream()) : null,
      );
      var detail = await site.getRoomDetail(roomId: webRid);
      expect(adapter.calls.map((e) => '${e.url.path} ${e.cookie}'), [
        '$enterPath ${DouyinSite.kDefaultCookie}',
      ]);
      expect(await namesOf(site, detail), ['超清', '高清', '标清']);
    });

    test('stale login: anonymous enter retry before the room page', () async {
      var site = DouyinSite()..cookie = login;
      var adapter = fake((call) {
        if (call.url.path != enterPath) return null;
        // 带登录时抖音没给直播间数据
        return call.cookie == login
            ? {'status_code': 20003, 'data': null}
            : enter(guestStream());
      });
      var detail = await site.getRoomDetail(roomId: webRid);
      expect(adapter.calls.map((e) => '${e.url.path} ${e.cookie}'), [
        '$enterPath $login',
        '$enterPath ${DouyinSite.kDefaultCookie}',
      ]);
      expect(await namesOf(site, detail), ['超清', '高清', '标清']);
      loginStaysOnDouyin(adapter);
    });

    test('login request fails on the network side: same retry', () async {
      var site = DouyinSite()..cookie = login;
      var adapter = fake(
        (call) => call.url.path == enterPath && call.cookie != login
            ? enter(guestStream())
            : null,
      );
      var detail = await site.getRoomDetail(roomId: webRid);
      expect(adapter.calls, hasLength(2));
      expect(detail.status, isTrue);
      expect(await namesOf(site, detail), ['超清', '高清', '标清']);
    });

    test('both enter requests fail: the page is read anonymously', () async {
      var site = DouyinSite()..cookie = login;
      // HEAD 拿匿名 Cookie 成功，网页本身读不到
      var adapter = fake(
        (call) =>
            call.url.path == '/$webRid' && call.method == 'HEAD' ? '' : null,
      );
      await expectLater(site.getRoomDetail(roomId: webRid), throwsA(anything));
      var get = adapter.calls.where(
        (e) => e.url.path == '/$webRid' && e.method == 'GET',
      );
      expect(get, hasLength(1));
      expect(get.single.cookie, isNot(contains('test-session')));
      // 网页前的 HEAD 也照游客，只带内置的 ttwid
      var head = adapter.calls.where((e) => e.method == 'HEAD');
      expect(head.map((e) => e.cookie), [DouyinSite.kDefaultCookie]);
      var enters = adapter.calls.where((e) => e.url.path == enterPath);
      expect(enters.map((e) => e.cookie), [login, DouyinSite.kDefaultCookie]);
      loginStaysOnDouyin(adapter);
    });

    test('anonymous user: a failed enter goes straight to the page', () async {
      var site = DouyinSite();
      var adapter = fake((call) => null);
      await expectLater(site.getRoomDetail(roomId: webRid), throwsA(anything));
      expect(adapter.calls.where((e) => e.url.path == enterPath), hasLength(1));
    });
  });

  group('19-digit room id', () {
    test('logged in: reflow without the login, then enter with it', () async {
      var site = DouyinSite()..cookie = login;
      var adapter = fake((call) {
        if (call.url.path == reflowPath) return reflow(guestStream());
        if (call.url.path == enterPath) {
          return enter(call.cookie == login ? stream4() : guestStream());
        }
        return null;
      });
      var detail = await site.getRoomDetail(roomId: roomId);
      var calls = adapter.calls.map(
        (e) => '${e.url.host}${e.url.path} ${e.cookie}',
      );
      expect(calls, [
        'webcast.amemv.com$reflowPath ${DouyinSite.kDefaultCookie}',
        'live.douyin.com$enterPath $login',
      ]);
      expect(detail.roomId, webRid);
      expect(await namesOf(site, detail), ['蓝光', '超清', '高清', '标清']);
      loginStaysOnDouyin(adapter);
    });

    test('no login: reflow only, unchanged', () async {
      var site = DouyinSite();
      var adapter = fake(
        (call) => call.url.path == reflowPath ? reflow(guestStream()) : null,
      );
      var detail = await site.getRoomDetail(roomId: roomId);
      expect(adapter.calls.map((e) => '${e.url.host} ${e.cookie}'), [
        'webcast.amemv.com ${DouyinSite.kDefaultCookie}',
      ]);
      expect(detail.roomId, webRid);
      expect(await namesOf(site, detail), ['超清', '高清', '标清']);
    });

    test('logged in but every webRid path fails: reflow data is used',
        () async {
      var site = DouyinSite()..cookie = login;
      var adapter = fake(
        (call) => call.url.path == reflowPath ? reflow(guestStream()) : null,
      );
      var detail = await site.getRoomDetail(roomId: roomId);
      expect(detail.status, isTrue);
      expect(await namesOf(site, detail), ['超清', '高清', '标清']);
      // reflow 已是游客的数据：带登录的一次没读到就用它，不再照游客重读
      // 接口或网页
      expect(adapter.calls.map((e) => '${e.url.host}${e.url.path}'), [
        'webcast.amemv.com$reflowPath',
        'live.douyin.com$enterPath',
      ]);
      expect(adapter.calls.last.cookie, login);
      loginStaysOnDouyin(adapter);
    });
  });

  group('PlayLogin.enabled off', () {
    tearDown(() {
      PlayLogin.enabled = true;
      CoreLog.enableLog = false;
      CoreLog.onPrintLog = null;
      CoreLog.requestLogType = RequestLogType.all;
    });

    /// 账号已登录、开关关闭时的直播间接口和游客的完全一样
    test('webRid: one enter request exactly as a guest', () async {
      var guestSite = DouyinSite();
      var guest = fake(
        (call) => call.url.path == enterPath ? enter(guestStream()) : null,
      );
      await guestSite.getRoomDetail(roomId: webRid);

      PlayLogin.enabled = false;
      var site = DouyinSite()..cookie = login;
      var adapter = fake(
        (call) => call.url.path == enterPath
            ? enter(call.cookie == login ? stream4() : guestStream())
            : null,
      );
      var detail = await site.getRoomDetail(roomId: webRid);
      expect(adapter.calls.map((e) => '${e.url.path} ${e.cookie}'), [
        '$enterPath ${DouyinSite.kDefaultCookie}',
      ]);
      expect(adapter.calls.single.headers, guest.calls.single.headers);
      expect(
        adapter.calls.single.url.queryParameters.keys,
        guest.calls.single.url.queryParameters.keys,
      );
      expect(await namesOf(site, detail), ['超清', '高清', '标清']);
      // 弹幕照常带登录
      expect((detail.danmakuData as DouyinDanmakuArgs).cookie, login);
    });

    test('webRid: a failed enter is not retried, the page is a guest\'s',
        () async {
      PlayLogin.enabled = false;
      var site = DouyinSite()..cookie = login;
      var adapter = fake(
        (call) =>
            call.url.path == '/$webRid' && call.method == 'HEAD' ? '' : null,
      );
      await expectLater(site.getRoomDetail(roomId: webRid), throwsA(anything));
      expect(adapter.calls.map((e) => '${e.method} ${e.url.path}'), [
        'GET $enterPath',
        'HEAD /$webRid',
        'GET /$webRid',
      ]);
      for (var call in adapter.calls) {
        expect(call.cookie, isNot(contains('test-session')), reason: '$call');
      }
    });

    test('19-digit room id: reflow only, as for a guest', () async {
      PlayLogin.enabled = false;
      var site = DouyinSite()..cookie = login;
      var adapter = fake((call) {
        if (call.url.path == reflowPath) return reflow(guestStream());
        if (call.url.path == enterPath) return enter(stream4());
        return null;
      });
      var detail = await site.getRoomDetail(roomId: roomId);
      expect(adapter.calls.map((e) => '${e.url.host} ${e.cookie}'), [
        'webcast.amemv.com ${DouyinSite.kDefaultCookie}',
      ]);
      expect(detail.roomId, webRid);
      expect(await namesOf(site, detail), ['超清', '高清', '标清']);
      expect((detail.danmakuData as DouyinDanmakuArgs).cookie, login);
    });

    test('no login: the switch changes nothing', () async {
      Future<List<String>> run() async {
        var site = DouyinSite();
        var adapter = fake((call) {
          if (call.url.path == enterPath) return enter(guestStream());
          if (call.url.path == reflowPath) return reflow(guestStream());
          return null;
        });
        await site.getRoomDetail(roomId: webRid);
        await site.getRoomDetail(roomId: roomId);
        return [
          for (var e in adapter.calls)
            '${e.method} ${e.url.host}${e.url.path} ${e.cookie}',
        ];
      }

      var on = await run();
      PlayLogin.enabled = false;
      expect(await run(), on);
    });

    test('qualities, play and picture-in-picture addresses: no requests, '
        'same result with the switch on and off', () async {
      var site = DouyinSite()..cookie = login;
      var adapter = fake((call) => null);
      var detail = LiveRoomDetail(
        roomId: webRid,
        title: '',
        cover: '',
        userName: '',
        userAvatar: '',
        online: 0,
        status: true,
        url: '',
        data: stream4(),
      );
      Future<List<String>> run() async {
        var out = <String>[];
        for (var q in await site.getPlayQualites(detail: detail)) {
          var play = await site.getPlayUrls(detail: detail, quality: q);
          var av = await site.getAvPlayerUrls(detail: detail, quality: q);
          out.add(
            '${q.quality} ${play.urls} ${play.headers} '
            '${av?.urls} ${av?.headers} ${av?.servedQuality} '
            '${av?.servedNote}',
          );
        }
        return out;
      }

      var on = await run();
      PlayLogin.enabled = false;
      var off = await run();
      expect(off, on);
      // 四档画面和仅音频
      expect(on, hasLength(5));
      expect(adapter.calls, isEmpty);
    });

    test('audience rank keeps the login', () async {
      PlayLogin.enabled = false;
      var site = DouyinSite()..cookie = login;
      var adapter = fake(
        (call) => call.url.path == '/webcast/ranklist/audience/'
            ? {'status_code': 0, 'data': {}}
            : null,
      );
      var detail = LiveRoomDetail(
        roomId: webRid,
        title: '',
        cover: '',
        userName: '',
        userAvatar: '',
        online: 0,
        status: true,
        url: '',
        danmakuData: DouyinDanmakuArgs(
          webRid: webRid,
          roomId: roomId,
          userId: '1',
          cookie: login,
          anchorId: '1',
          secAnchorId: 'sec',
        ),
      );
      try {
        await site.getRank('online', detail: detail);
      } catch (_) {}
      expect(adapter.calls.map((e) => e.cookie), [login]);
    });

    test('log lines say 开关关闭 and carry no cookie', () async {
      var lines = <String>[];
      CoreLog.requestLogType = RequestLogType.short;
      CoreLog.enableLog = true;
      CoreLog.onPrintLog = (level, message) => lines.add(message);
      PlayLogin.enabled = false;
      var site = DouyinSite()..cookie = login;
      fake((call) => call.url.path == enterPath ? enter(guestStream()) : null);
      await site.getRoomDetail(roomId: webRid);
      expect(
        lines.where((e) => e.startsWith('抖音读直播间')),
        ['抖音读直播间 $webRid：开关关闭，清晰度 超清/高清/标清'],
      );
      for (var line in lines) {
        expect(line, isNot(contains('test-session')));
      }
      PlayLogin.enabled = true;
      lines.clear();
      var guest = DouyinSite();
      await guest.getRoomDetail(roomId: webRid);
      expect(
        lines.where((e) => e.startsWith('抖音读直播间')),
        ['抖音读直播间 $webRid：游客，清晰度 超清/高清/标清'],
      );
      lines.clear();
      await site.getRoomDetail(roomId: webRid);
      expect(
        lines.where((e) => e.startsWith('抖音读直播间')),
        ['抖音读直播间 $webRid：带登录，清晰度 超清/高清/标清'],
      );
      for (var line in lines) {
        expect(line, isNot(contains('test-session')));
      }
    });
  });

  group('douyinQualitySummary', () {
    test('names high to low, disabled tiers marked', () {
      var data = stream4();
      var qualities =
          data['live_core_sdk_data']['pull_data']['options']['qualities']
              as List;
      (qualities.last as Map)['disable'] = 1;
      expect(douyinQualitySummary(data), '蓝光(disable)/超清/高清/标清');
    });

    test('no list', () {
      expect(douyinQualitySummary(null), '无');
      expect(douyinQualitySummary({'live_core_sdk_data': 'x'}), '无');
    });
  });
}
