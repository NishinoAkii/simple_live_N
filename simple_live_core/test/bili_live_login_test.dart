import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/bili_web.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:test/test.dart';

// 直播间取流带登录：直播间页面、清晰度列表、播放地址、画中画地址都带登录 Cookie；
// 带登录的请求出错时照游客再读一次，之后一段时间内照游客读；没登录时和原来一样；
// 关了“播放时使用登录账号”时这些请求都照游客发（页面也是）。
// 数据都是编的，Cookie 是假的，地址用占位主机，不访问网络

const _login = 'SESSDATA=fake-sess; bili_jct=fake-jct; DedeUserID=1';
const _imgKey = '7cd084941338484aae1ad9425b84077c';
const _subKey = '4932caff0ff746eab6f01bf08b70ac45';
const _playPath = '/xlive/web-room/v2/index/getRoomPlayInfo';
const _danmuPath = '/xlive/web-room/v1/index/getDanmuInfo';
const _navPath = '/x/web-interface/nav';
const _spiPath = '/x/frontend/finger/spi';

/// 假的哔哩哔哩：带 SESSDATA 的 getRoomPlayInfo 给 [loginReply]，否则给 [guestReply]；
/// 直播间页面里的播放信息（roomInitRes）同样按带没带 SESSDATA 给这两份。
/// [loginStatus] 不为 200 时带登录的请求返回这个 HTTP 状态；
/// [down] 时所有请求连不上，[loginDown] 时带登录的请求连不上；
/// [spiReply] 不为空时 finger/spi 返回它；nav 给固定的 WBI 密钥；
/// [onRequest] 在每个请求到达时调用
class BiliPlayFakeAdapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  Object? loginReply;
  Object? guestReply;
  Object? spiReply;
  int loginStatus = 200;
  bool down = false;
  bool loginDown = false;
  void Function(RequestOptions)? onRequest;

  static bool hasLogin(RequestOptions o) =>
      '${o.headers['cookie'] ?? ''}'.contains('SESSDATA=');

  Iterable<RequestOptions> of(String path) =>
      requests.where((e) => e.uri.path == path);

  ResponseBody _json(Object? body, [int status = 200]) =>
      ResponseBody.fromString(
        jsonEncode(body),
        status,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    onRequest?.call(options);
    var login = hasLogin(options);
    if (down || (login && loginDown)) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'offline',
      );
    }
    var path = options.uri.path;
    if (options.uri.host == 'live.bilibili.com') {
      return ResponseBody.fromString(
        _page(login ? loginReply : guestReply),
        200,
        headers: {
          Headers.contentTypeHeader: ['text/html; charset=utf-8'],
        },
      );
    }
    if (path == _navPath) {
      return _json({
        'code': login ? 0 : -101,
        'data': {
          'isLogin': login,
          'wbi_img': {
            'img_url': 'https://i0.example/bfs/wbi/$_imgKey.png',
            'sub_url': 'https://i0.example/bfs/wbi/$_subKey.png',
          },
        },
      });
    }
    if (spiReply != null && path == _spiPath) {
      return _json(spiReply);
    }
    if (path == _danmuPath) {
      return _json({
        'code': 0,
        'data': {
          'token': 'fake-token',
          'host_list': [
            {'host': 'chat.example'},
          ],
        },
      });
    }
    if (path != _playPath) {
      return ResponseBody.fromString('not found', 404);
    }
    if (login && loginStatus != 200) {
      return ResponseBody.fromString('error', loginStatus);
    }
    return _json(login ? loginReply : guestReply);
  }

  @override
  void close({bool force = false}) {}
}

/// 直播间页面：房间信息和播放信息（[play] 是 getRoomPlayInfo 的整个返回）
String _page(Object? play) {
  var state = {
    'roomInitRes': play,
    'roomInfoRes': {
      'code': 0,
      'data': {
        'room_info': {
          'room_id': 1,
          'uid': 7,
          'title': 't',
          'cover': 'https://i.example/c.jpg',
          'online': 1,
          'live_status': 1,
          'live_start_time': 0,
          'description': '',
          'parent_area_id': 9,
          'area_id': 371,
        },
        'anchor_info': {
          'base_info': {'uname': 'u', 'face': 'https://i.example/f.jpg'},
        },
      },
    },
  };
  return '<html><head></head><body><script>window.__NEPTUNE_IS_MY_WAIFU__='
      '${jsonEncode(state)};</script><script>var x=1</script></body></html>';
}

const _desc = [
  {'qn': 10000, 'desc': '原画'},
  {'qn': 400, 'desc': '蓝光'},
  {'qn': 250, 'desc': '超清'},
  {'qn': 150, 'desc': '高清'},
];

/// FLV、HLS（TS、fMP4）各一路 H.264，都给 [qn]；可选清晰度是 [accept]
Map _room(int qn, List<int> accept) {
  Map codec(String path) => {
    'codec_name': 'avc',
    'current_qn': qn,
    'accept_qn': accept,
    'base_url': path,
    'url_info': [
      {'host': 'https://a.example', 'extra': 'k=0'},
    ],
  };
  return {
    'code': 0,
    'data': {
      'playurl_info': {
        'playurl': {
          'g_qn_desc': _desc,
          'stream': [
            {
              'protocol_name': 'http_stream',
              'format': [
                {
                  'format_name': 'flv',
                  'codec': [codec('/live/1_$qn.flv?')],
                },
              ],
            },
            {
              'protocol_name': 'http_hls',
              'format': [
                {
                  'format_name': 'fmp4',
                  'codec': [codec('/live/1_$qn/index.m3u8?')],
                },
                {
                  'format_name': 'ts',
                  'codec': [codec('/live/1_${qn}_ts/index.m3u8?')],
                },
              ],
            },
          ],
        },
      },
    },
  };
}

void main() {
  late HttpClientAdapter original;
  late BiliPlayFakeAdapter adapter;
  late BiliBiliSite site;
  late List<String> logs;
  late RequestLogType logType;
  late DateTime now;
  LiveRoomDetail roomOf(String id) => LiveRoomDetail(
    roomId: id,
    title: '',
    cover: '',
    userName: '',
    userAvatar: '',
    online: 0,
    status: true,
    url: '',
    introduction: '',
    notice: '',
    danmakuData: null,
  );
  var detail = roomOf('1');
  var origin = LivePlayQuality(quality: '原画', data: 10000);
  const guestCookie = 'buvid3=fake-b3;buvid4=fake-b4;';

  setUp(() {
    original = HttpClient.instance.dio.httpClientAdapter;
    adapter = BiliPlayFakeAdapter()
      // 登录用户：有原画；游客：最高蓝光（假的服务器这样分，只为看出用的是哪份）
      ..loginReply = _room(10000, [10000, 400, 250, 150])
      ..guestReply = _room(400, [400, 250, 150]);
    HttpClient.instance.dio.httpClientAdapter = adapter;
    // 已有 WBI 密钥（nav 见“WBI 签名”）
    BiliBiliSite.kImgKey = _imgKey;
    BiliBiliSite.kSubKey = _subKey;
    now = DateTime(2026, 1, 1, 12);
    site = BiliBiliSite()
      ..buvid3 = 'fake-b3'
      ..buvid4 = 'fake-b4'
      ..playClock = (() => now);
    logs = [];
    logType = CoreLog.requestLogType;
    // 和 App 一样只记地址
    CoreLog.requestLogType = RequestLogType.short;
    CoreLog.onPrintLog = (_, String msg) => logs.add(msg);
  });

  tearDown(() {
    HttpClient.instance.dio.httpClientAdapter = original;
    BiliBiliSite.kImgKey = '';
    BiliBiliSite.kSubKey = '';
    CoreLog.requestLogType = logType;
    CoreLog.onPrintLog = null;
    PlayLogin.enabled = true;
  });

  String cookieOf(RequestOptions o) => '${o.headers['cookie'] ?? ''}';

  /// 去掉每次都变的 wts、w_rid 以后的请求地址
  String unsigned(RequestOptions o) => o.uri
      .replace(
        queryParameters: Map.of(o.uri.queryParameters)
          ..remove('wts')
          ..remove('w_rid'),
      )
      .toString();

  void expectOnlyLiveApi() {
    for (var r in adapter.requests) {
      expect(r.uri.host, 'api.live.bilibili.com');
    }
  }

  void expectNoSecretInLogs() {
    for (var line in logs) {
      expect(line, isNot(contains('fake-sess')));
      expect(line, isNot(contains('fake-jct')));
    }
  }

  /// 照游客的请求头：除了 Cookie 都和带登录时一样（同一个浏览器身份）
  void expectGuestHeaders(RequestOptions r, [String cookie = guestCookie]) {
    expect(cookieOf(r), cookie);
    var web = BiliWeb.apiHeaders();
    for (var key in web.keys) {
      expect(r.headers[key], web[key], reason: key);
    }
  }

  group('没登录', () {
    test('清晰度、取流、画中画各请求一次，不带 SESSDATA，同原来', () async {
      var list = await site.getPlayQualites(detail: detail);
      expect(list.map((e) => e.data), [400, 250, 150]);
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      var av = await site.getAvPlayerUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(3));
      var header = await site.getHeader();
      for (var r in adapter.requests) {
        expect(cookieOf(r), guestCookie);
        expect(cookieOf(r), header['cookie']);
        expectGuestHeaders(r);
      }
      expect(play.urls.first, 'https://a.example/live/1_400.flv?k=0');
      expect(play.servedQuality, '蓝光');
      expect(play.servedNote, '哔哩哔哩没有提供所选清晰度，登录后可能可用');
      expect(av!.servedNote, play.servedNote);
      expect(av.urls.first, 'https://a.example/live/1_400/index.m3u8?k=0');
      expectOnlyLiveApi();
    });

    test('没有地址时日志写没有线路，不写所选的一档', () async {
      adapter.guestReply = {
        'code': 0,
        'data': {'live_status': 1, 'playurl_info': null},
      };
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(play.urls, isEmpty);
      expect(logs, contains(contains('给的是 没有线路（游客，0 条线路）')));
      expect(logs, isNot(contains(contains('所选的一档'))));
    });
  });

  group('登录后', () {
    setUp(() => site.cookie = _login);

    test('清晰度列表带登录 Cookie：列出登录用户的清晰度', () async {
      var list = await site.getPlayQualites(detail: detail);
      expect(adapter.requests, hasLength(1));
      expect(cookieOf(adapter.requests.single), contains('SESSDATA=fake-sess'));
      expect(list.map((e) => e.data), [10000, 400, 250, 150]);
      expect(logs, contains(contains('哔哩哔哩清晰度：10000/400/250/150（带登录）')));
      expectOnlyLiveApi();
      expectNoSecretInLogs();
    });

    test('播放地址带登录 Cookie：拿到原画，播放请求头不带 Cookie', () async {
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      var r = adapter.requests.single;
      expect(cookieOf(r), contains('SESSDATA=fake-sess'));
      // 登录 Cookie 里没有 buvid3 时补上
      expect(cookieOf(r), contains('buvid3=fake-b3'));
      expect(r.uri.queryParameters['qn'], '10000');
      expect(play.urls.first, 'https://a.example/live/1_10000.flv?k=0');
      expect(play.servedQuality, isNull);
      expect(play.servedNote, isNull);
      expect(play.headers, BiliBiliSite.kPlayHeaders);
      expect(
        play.headers!.keys.map((e) => e.toLowerCase()),
        isNot(contains('cookie')),
      );
      for (var url in play.urls) {
        expect(url, isNot(contains('fake-sess')));
      }
      expect(logs, contains(contains('请求 qn 10000，给的是 所选的一档（带登录')));
      expectOnlyLiveApi();
      expectNoSecretInLogs();
    });

    test('画中画地址也带登录 Cookie', () async {
      var av = await site.getAvPlayerUrls(detail: detail, quality: origin);
      var r = adapter.requests.single;
      expect(cookieOf(r), contains('SESSDATA=fake-sess'));
      expect(r.uri.queryParameters['qn'], '10000');
      expect(av!.urls.first, 'https://a.example/live/1_10000/index.m3u8?k=0');
      expect(av.servedQuality, isNull);
      expect(av.headers, BiliBiliSite.kPlayHeaders);
      expect(logs, contains(contains('哔哩哔哩画中画取流：请求 qn 10000')));
      expectNoSecretInLogs();
    });

    test('登录了还是没给原画：说明暂时没有提供，不提示登录', () async {
      adapter.loginReply = _room(250, [10000, 400, 250, 150]);
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(1));
      expect(play.servedQuality, '超清');
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
      expect(logs, contains(contains('给的是 超清（带登录')));
    });

    test('登录被拒（code -101）：照游客再读一次，照样能播', () async {
      adapter.loginReply = {'code': -101, 'message': '账号未登录', 'data': null};
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(2));
      expect(cookieOf(adapter.requests[0]), contains('SESSDATA=fake-sess'));
      expectGuestHeaders(adapter.requests[1]);
      // 游客那次用同样的参数和签名
      expect(
        adapter.requests[1].uri.queryParameters,
        adapter.requests[0].uri.queryParameters,
      );
      expect(play.urls.first, 'https://a.example/live/1_400.flv?k=0');
      expect(play.servedQuality, '蓝光');
      expect(play.servedNote, '哔哩哔哩登录未生效，已按游客播放，可重新登录后再试');
      expect(logs, contains(contains('接下来照游客读')));
      expect(logs, contains(contains('给的是 蓝光（游客')));
      expectOnlyLiveApi();
      expectNoSecretInLogs();
    });

    test('带登录的请求 HTTP 出错：照游客再读，不说登录未生效', () async {
      adapter.loginStatus = 412;
      var list = await site.getPlayQualites(detail: detail);
      expect(list.map((e) => e.data), [400, 250, 150]);
      var av = await site.getAvPlayerUrls(detail: detail, quality: origin);
      expect(av!.urls.first, 'https://a.example/live/1_400/index.m3u8?k=0');
      // 412 是风控，不是登录的问题
      expect(av.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
      // 第二次在等待期内，直接照游客读
      expect(
        adapter.requests.map((e) => BiliPlayFakeAdapter.hasLogin(e)),
        [true, false, false],
      );
      expectNoSecretInLogs();
    });

    test('code 不为 0 也不是 -101：照游客读，说明不提登录', () async {
      adapter.loginReply = {'code': -352, 'message': '-352', 'data': null};
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(2));
      expect(play.servedQuality, '蓝光');
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
    });

    test('带登录没成功后 5 分钟内照游客读，过后再试带登录', () async {
      adapter.loginReply = {'code': -101, 'message': '账号未登录', 'data': null};
      await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(2));
      // 等待期内：清晰度、取流、画中画都只发游客的请求，说明照旧
      now = now.add(const Duration(minutes: 4));
      await site.getPlayQualites(detail: detail);
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      await site.getAvPlayerUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(5));
      expect(
        adapter.requests.skip(2).map((e) => BiliPlayFakeAdapter.hasLogin(e)),
        [false, false, false],
      );
      expect(play.servedNote, '哔哩哔哩登录未生效，已按游客播放，可重新登录后再试');
      // 过了等待期，登录恢复：带登录读到原画
      now = now.add(const Duration(minutes: 2));
      adapter.loginReply = _room(10000, [10000, 400, 250, 150]);
      play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(6));
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.last), isTrue);
      expect(play.servedNote, isNull);
      // 之后不再有等待期
      now = now.add(const Duration(seconds: 1));
      await site.getPlayUrls(detail: detail, quality: origin);
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.last), isTrue);
    });

    test('换了账号时不等，马上带新的登录读', () async {
      adapter.loginReply = {'code': -101, 'message': '账号未登录', 'data': null};
      await site.getPlayUrls(detail: detail, quality: origin);
      site.cookie = 'SESSDATA=fake-sess2; bili_jct=fake-jct2; DedeUserID=2';
      adapter.loginReply = _room(10000, [10000, 400, 250, 150]);
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(3));
      expect(cookieOf(adapter.requests.last), contains('SESSDATA=fake-sess2'));
      expect(play.servedQuality, isNull);
    });

    test('游客也读不到：抛出游客那次的错误', () async {
      adapter.loginReply = {'code': -352, 'message': '风控校验失败'};
      adapter.guestReply = {'code': -352, 'message': '风控校验失败'};
      await expectLater(
        site.getPlayUrls(detail: detail, quality: origin),
        throwsA(
          isA<CoreError>().having((e) => e.message, 'message', '风控校验失败'),
        ),
      );
      expect(adapter.requests, hasLength(2));
    });

    test('游客也读不到（直播间本身的错误）：不进等待期，别的直播间照样带登录', () async {
      var error = {'code': 19002005, 'message': '房间已加密'};
      adapter.loginReply = error;
      adapter.guestReply = error;
      await expectLater(
        site.getPlayUrls(detail: detail, quality: origin),
        throwsA(isA<CoreError>()),
      );
      adapter.loginReply = _room(10000, [10000, 400, 250, 150]);
      adapter.guestReply = _room(400, [400, 250, 150]);
      adapter.requests.clear();
      var play = await site.getPlayUrls(detail: roomOf('2'), quality: origin);
      expect(adapter.requests, hasLength(1));
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.single), isTrue);
      expect(play.servedQuality, isNull);
      expect(play.servedNote, isNull);
    });

    test('清晰度列表两次都读不到：报游客那次的错误，不进等待期', () async {
      adapter.loginReply = {'code': -352, 'message': '-352'};
      adapter.guestReply = {'code': -352, 'message': '-352'};
      await expectLater(
        site.getPlayQualites(detail: detail),
        throwsA(
          isA<CoreError>().having(
            (e) => e.message,
            'message',
            '读取播放地址失败(-352)',
          ),
        ),
      );
      expect(adapter.requests, hasLength(2));
      adapter.loginReply = _room(10000, [10000, 400, 250, 150]);
      var list = await site.getPlayQualites(detail: detail);
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.last), isTrue);
      expect(list.map((e) => e.data), [10000, 400, 250, 150]);
    });

    test('断网：不进等待期，网络恢复后带登录读', () async {
      adapter.down = true;
      await expectLater(
        site.getPlayUrls(detail: detail, quality: origin),
        throwsA(isA<CoreError>()),
      );
      adapter.down = false;
      now = now.add(const Duration(seconds: 10));
      adapter.requests.clear();
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(1));
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.single), isTrue);
      expect(play.servedQuality, isNull);
    });

    test('带登录的请求没连上、游客的读到了：这次照游客播，不进等待期', () async {
      adapter.loginDown = true;
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(
        adapter.requests.map((e) => BiliPlayFakeAdapter.hasLogin(e)),
        [true, false],
      );
      expect(play.servedQuality, '蓝光');
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
      adapter.loginDown = false;
      play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.last), isTrue);
      expect(play.servedQuality, isNull);
    });

    test('带登录的请求发出后关了开关：说明按这次的请求，不说开关关闭', () async {
      adapter.loginReply = _room(250, [10000, 400, 250, 150]);
      adapter.onRequest = (_) => PlayLogin.enabled = false;
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.single), isTrue);
      expect(play.servedQuality, '超清');
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
      expect(logs, contains(contains('给的是 超清（带登录')));
    });

    test('退出登录后不再带 SESSDATA', () async {
      site.cookie = '';
      await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(1));
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.single), isFalse);
    });
  });

  group('关了“播放时使用登录账号”', () {
    setUp(() => PlayLogin.enabled = false);

    test('登录着：清晰度、取流、画中画都照游客发，不带 SESSDATA', () async {
      site.cookie = _login;
      var list = await site.getPlayQualites(detail: detail);
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      var av = await site.getAvPlayerUrls(detail: detail, quality: origin);
      // 每个只发一次，和游客的请求一样
      expect(adapter.requests, hasLength(3));
      for (var r in adapter.requests) {
        expectGuestHeaders(r);
      }
      expect(list.map((e) => e.data), [400, 250, 150]);
      expect(play.urls.first, 'https://a.example/live/1_400.flv?k=0');
      expect(play.servedQuality, '蓝光');
      expect(play.servedNote, PlayLogin.offNote);
      expect(av!.servedNote, PlayLogin.offNote);
      expect(play.headers, BiliBiliSite.kPlayHeaders);
      expect(logs, contains(contains('哔哩哔哩清晰度：400/250/150（开关关闭）')));
      expect(logs, contains(contains('给的是 蓝光（开关关闭，')));
      expect(logs, isNot(contains(contains('带登录'))));
      expectOnlyLiveApi();
      expectNoSecretInLogs();
    });

    test('之前登录被拒过：说明仍是开关关闭，不说登录未生效', () async {
      site.cookie = _login;
      PlayLogin.enabled = true;
      adapter.loginReply = {'code': -101, 'message': '账号未登录', 'data': null};
      await site.getPlayUrls(detail: detail, quality: origin);
      PlayLogin.enabled = false;
      adapter.requests.clear();
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      var av = await site.getAvPlayerUrls(detail: detail, quality: origin);
      expect(adapter.requests, hasLength(2));
      expect(adapter.requests.any(BiliPlayFakeAdapter.hasLogin), isFalse);
      expect(play.servedNote, PlayLogin.offNote);
      expect(av!.servedNote, PlayLogin.offNote);
    });

    test('给的就是所选的一档时没有说明', () async {
      site.cookie = _login;
      var play = await site.getPlayUrls(
        detail: detail,
        quality: LivePlayQuality(quality: '蓝光', data: 400),
      );
      expect(play.servedQuality, isNull);
      expect(play.servedNote, isNull);
    });

    test('没登录：请求和开着时一样，不提示去登录', () async {
      await site.getPlayQualites(detail: detail);
      await site.getPlayUrls(detail: detail, quality: origin);
      var off = [
        for (var r in adapter.requests)
          (unsigned(r), cookieOf(r), r.headers['user-agent']),
      ];
      PlayLogin.enabled = true;
      adapter.requests.clear();
      await site.getPlayQualites(detail: detail);
      await site.getPlayUrls(detail: detail, quality: origin);
      var on = [
        for (var r in adapter.requests)
          (unsigned(r), cookieOf(r), r.headers['user-agent']),
      ];
      expect(off, on);
      PlayLogin.enabled = false;
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(play.servedNote, PlayLogin.offNote);
      expect(logs, contains(contains('（游客）')));
    });

    test('还没有 buvid3：取 buvid 的请求也不带登录 Cookie', () async {
      site.cookie = _login;
      site.buvid3 = '';
      site.buvid4 = '';
      adapter.spiReply = {
        'code': 0,
        'data': {'b_3': 'spi-b3', 'b_4': 'spi-b4'},
      };
      var list = await site.getPlayQualites(detail: detail);
      await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests.where(BiliPlayFakeAdapter.hasLogin), isEmpty);
      expect(adapter.requests.map((e) => e.uri.path), [
        _spiPath,
        _playPath,
        _playPath,
      ]);
      expect(adapter.requests.first.headers.containsKey('cookie'), isFalse);
      expect(cookieOf(adapter.requests[1]), 'buvid3=spi-b3;buvid4=spi-b4;');
      expect(cookieOf(adapter.requests[2]), 'buvid3=spi-b3;buvid4=spi-b4;');
      expect(list.map((e) => e.data), [400, 250, 150]);
      expectNoSecretInLogs();
    });

    test('登录 Cookie 里的 buvid3 在最后（没有分号）：游客请求带上它', () async {
      site.cookie = 'SESSDATA=fake-sess; bili_jct=fake-jct; buvid3=dev-b3';
      site.buvid3 = '';
      site.buvid4 = '';
      await site.getPlayQualites(detail: detail);
      expect(adapter.requests, hasLength(1));
      expect(cookieOf(adapter.requests.single), 'buvid3=dev-b3;buvid4=;');
      adapter.requests.clear();
      site.cookie = 'SESSDATA=fake-sess; buvid3=dev-b3; buvid4=dev-b4; x=1';
      await site.getPlayUrls(detail: detail, quality: origin);
      expect(cookieOf(adapter.requests.single), 'buvid3=dev-b3;buvid4=dev-b4;');
    });

    test('LIVE_BUVID 照样带上：和没登录时的请求头一样', () async {
      site.savedLiveBuvid = 'AUTO1111111111111111';
      await site.getPlayQualites(detail: detail);
      var guest = cookieOf(adapter.requests.single);
      expect(guest, '${guestCookie}LIVE_BUVID=AUTO1111111111111111;');
      site.cookie = _login;
      adapter.requests.clear();
      await site.getPlayQualites(detail: detail);
      expectGuestHeaders(adapter.requests.single, guest);
      // 登录 Cookie 里有 LIVE_BUVID 时用它（同带登录的请求）
      site.cookie = '$_login; LIVE_BUVID=AUTO2222222222222222';
      adapter.requests.clear();
      await site.getPlayQualites(detail: detail);
      expect(
        cookieOf(adapter.requests.single),
        '${guestCookie}LIVE_BUVID=AUTO2222222222222222;',
      );
    });

    test('游客的请求发出后打开开关：说明仍按开关关闭', () async {
      site.cookie = _login;
      adapter.onRequest = (_) => PlayLogin.enabled = true;
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(BiliPlayFakeAdapter.hasLogin(adapter.requests.single), isFalse);
      expect(play.servedNote, PlayLogin.offNote);
      expect(logs, contains(contains('给的是 蓝光（开关关闭，')));
    });

    test('只管取流：弹幕、关注等用的请求头照样带登录', () async {
      site.cookie = _login;
      var header = await site.getHeader();
      expect(header['cookie'], contains('SESSDATA=fake-sess'));
    });

    test('再打开：马上带登录读', () async {
      site.cookie = _login;
      await site.getPlayUrls(detail: detail, quality: origin);
      PlayLogin.enabled = true;
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(
        adapter.requests.map((e) => BiliPlayFakeAdapter.hasLogin(e)),
        [false, true],
      );
      expect(play.servedQuality, isNull);
    });
  });

  group('直播间页面（清晰度和第一次取流用页面里的播放信息）', () {
    test('登录着：页面带登录打开，清晰度和原画都用页面里的那份', () async {
      site.cookie = _login;
      var room = await site.getRoomDetail(roomId: '1');
      expect(adapter.requests.map((e) => e.uri.path), ['/1', _danmuPath]);
      var page = adapter.requests.first;
      expect(page.uri.host, 'live.bilibili.com');
      expect(cookieOf(page), contains('SESSDATA=fake-sess'));
      expect(page.headers['sec-fetch-mode'], 'navigate');
      var list = await site.getPlayQualites(detail: room);
      var play = await site.getPlayUrls(detail: room, quality: list.first);
      expect(adapter.requests, hasLength(2));
      expect(list.map((e) => e.data), [10000, 400, 250, 150]);
      expect(play.urls.first, 'https://a.example/live/1_10000.flv?k=0');
      expect(play.servedQuality, isNull);
      expect(logs, contains(contains('哔哩哔哩清晰度：10000/400/250/150（带登录）')));
      // 页面里的那份只用一次
      await site.getPlayUrls(detail: room, quality: list.first);
      expect(adapter.of(_playPath), hasLength(1));
      expect(BiliPlayFakeAdapter.hasLogin(adapter.of(_playPath).single), isTrue);
    });

    test('关了开关：页面照游客打开，弹幕信息照样带登录', () async {
      site.cookie = _login;
      PlayLogin.enabled = false;
      var room = await site.getRoomDetail(roomId: '1');
      var page = adapter.requests.first;
      expect(page.uri.host, 'live.bilibili.com');
      expect(cookieOf(page), guestCookie);
      var web = BiliWeb.pageHeaders();
      for (var key in web.keys) {
        expect(page.headers[key], web[key], reason: key);
      }
      // 弹幕：token 请求和连接用的 Cookie 带登录
      expect(BiliPlayFakeAdapter.hasLogin(adapter.of(_danmuPath).single), isTrue);
      var args = room.danmakuData as BiliBiliDanmakuArgs;
      expect(args.cookie, contains('SESSDATA=fake-sess'));
      expect(args.uid, 1);

      var list = await site.getPlayQualites(detail: room);
      expect(list.map((e) => e.data), [400, 250, 150]);
      expect(adapter.of(_playPath), isEmpty);
      expect(logs, contains(contains('哔哩哔哩清晰度：400/250/150（开关关闭）')));
      // 页面里是蓝光：选蓝光时直接用
      var play = await site.getPlayUrls(
        detail: room,
        quality: LivePlayQuality(quality: '蓝光', data: 400),
      );
      expect(adapter.of(_playPath), isEmpty);
      expect(play.urls.first, 'https://a.example/live/1_400.flv?k=0');
      expect(play.servedNote, isNull);
      // 选原画：照游客请求，说明是开关关着
      play = await site.getPlayUrls(detail: room, quality: origin);
      expect(adapter.of(_playPath).single.headers['cookie'], guestCookie);
      expect(play.servedQuality, '蓝光');
      expect(play.servedNote, PlayLogin.offNote);
    });

    test('打开页面以后关了开关：不用页面里带登录的那份，照游客重新读', () async {
      site.cookie = _login;
      var room = await site.getRoomDetail(roomId: '1');
      PlayLogin.enabled = false;
      var list = await site.getPlayQualites(detail: room);
      expect(list.map((e) => e.data), [400, 250, 150]);
      var request = adapter.of(_playPath).single;
      expectGuestHeaders(request);
      var play = await site.getPlayUrls(detail: room, quality: origin);
      expect(play.servedNote, PlayLogin.offNote);
      expect(adapter.requests.where(BiliPlayFakeAdapter.hasLogin), hasLength(2));
    });

    test('照游客打开页面以后打开开关：带登录重新读', () async {
      site.cookie = _login;
      PlayLogin.enabled = false;
      var room = await site.getRoomDetail(roomId: '1');
      PlayLogin.enabled = true;
      var list = await site.getPlayQualites(detail: room);
      expect(list.map((e) => e.data), [10000, 400, 250, 150]);
      expect(BiliPlayFakeAdapter.hasLogin(adapter.of(_playPath).single), isTrue);
      var play = await site.getPlayUrls(detail: room, quality: origin);
      expect(adapter.of(_playPath), hasLength(1));
      expect(play.servedQuality, isNull);
    });

    test('换了账号：不用旧账号打开的页面里的那份', () async {
      site.cookie = _login;
      var room = await site.getRoomDetail(roomId: '1');
      site.cookie = 'SESSDATA=fake-sess2; bili_jct=fake-jct2; DedeUserID=2';
      await site.getPlayQualites(detail: room);
      expect(
        cookieOf(adapter.of(_playPath).single),
        contains('SESSDATA=fake-sess2'),
      );
    });

    test('等待期内打开直播间：页面也照游客打开，说明登录未生效', () async {
      site.cookie = _login;
      adapter.loginReply = {'code': -101, 'message': '账号未登录', 'data': null};
      await site.getPlayUrls(detail: detail, quality: origin);
      adapter.requests.clear();
      now = now.add(const Duration(minutes: 1));
      var room = await site.getRoomDetail(roomId: '1');
      expect(cookieOf(adapter.requests.first), guestCookie);
      var list = await site.getPlayQualites(detail: room);
      var play = await site.getPlayUrls(detail: room, quality: origin);
      expect(list.map((e) => e.data), [400, 250, 150]);
      expect(play.servedNote, '哔哩哔哩登录未生效，已按游客播放，可重新登录后再试');
      expect(adapter.of(_playPath).any(BiliPlayFakeAdapter.hasLogin), isFalse);
    });

    test('没登录：页面的请求头和以前一样（getHeader 的 Cookie）', () async {
      site.savedLiveBuvid = 'AUTO1111111111111111';
      var room = await site.getRoomDetail(roomId: '1');
      var page = adapter.requests.first;
      expect(cookieOf(page), (await site.getHeader())['cookie']);
      expect(cookieOf(page), contains('LIVE_BUVID=AUTO1111111111111111'));
      var list = await site.getPlayQualites(detail: room);
      expect(list.map((e) => e.data), [400, 250, 150]);
      expect(adapter.of(_playPath), isEmpty);
    });

    test('页面的播放信息超过 50 分钟不再用', () async {
      site.cookie = _login;
      var room = await site.getRoomDetail(roomId: '1');
      now = now.add(const Duration(minutes: 51));
      await site.getPlayQualites(detail: room);
      expect(adapter.of(_playPath), hasLength(1));
    });
  });

  group('WBI 签名', () {
    setUp(() {
      BiliBiliSite.kImgKey = '';
      BiliBiliSite.kSubKey = '';
      site.cookie = _login;
    });

    /// 按网页端的算法重新算一遍 w_rid
    String sign(Map<String, String> query) {
      var params = Map.of(query)..remove('w_rid');
      var keys = params.keys.toList()..sort();
      var text = keys
          .map((k) => '$k=${Uri.encodeQueryComponent(params[k]!)}')
          .join('&');
      var mixin = site.getMixinKey(_imgKey + _subKey);
      return md5.convert(utf8.encode('$text$mixin')).toString();
    }

    test('先读 nav 取密钥；带登录和照游客的两次用同一份签过名的参数', () async {
      adapter.loginReply = {'code': -101, 'message': '账号未登录', 'data': null};
      var play = await site.getPlayUrls(detail: detail, quality: origin);
      expect(adapter.requests.map((e) => e.uri.path), [
        _navPath,
        _playPath,
        _playPath,
      ]);
      var plays = adapter.of(_playPath).toList();
      var query = plays.first.uri.queryParameters;
      expect(query['w_rid'], sign(query));
      expect(query['qn'], '10000');
      expect(query['web_location'], BiliBiliSite.kWebLocation);
      expect(query['room_id'], '1');
      expect(plays.last.uri.queryParameters, query);
      expect(plays.map(BiliPlayFakeAdapter.hasLogin), [true, false]);
      expect(play.servedQuality, '蓝光');
    });

    test('关了开关：取流的请求照游客发，签名照样对', () async {
      PlayLogin.enabled = false;
      var list = await site.getPlayQualites(detail: detail);
      expect(list.map((e) => e.data), [400, 250, 150]);
      var request = adapter.of(_playPath).single;
      expectGuestHeaders(request);
      expect(
        request.uri.queryParameters['w_rid'],
        sign(request.uri.queryParameters),
      );
      expect(adapter.of(_navPath), hasLength(1));
    });
  });

  group('parseBiliLivePlayUrl 的说明', () {
    test('开关关闭时降档说明是 offNote，不提登录', () {
      var data = _room(400, [10000, 400])['data'];
      for (var loggedIn in [true, false]) {
        var play = parseBiliLivePlayUrl(
          data,
          10000,
          loggedIn: loggedIn,
          loginFailed: loggedIn,
          loginOff: true,
        );
        expect(play.servedNote, PlayLogin.offNote);
      }
      // 给的比所选的高时不是开关的原因
      var play = parseBiliLivePlayUrl(data, 250, loginOff: true);
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
    });

    test('游客的返回给的更高时不提示登录问题', () {
      var play = parseBiliLivePlayUrl(
        (_room(250, [10000, 250, 150])['data']),
        150,
        loggedIn: true,
        loginFailed: true,
      );
      expect(play.servedQuality, '超清');
      expect(play.servedNote, '哔哩哔哩暂时没有提供所选清晰度');
    });
  });
}
