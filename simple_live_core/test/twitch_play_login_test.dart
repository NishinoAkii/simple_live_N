// Twitch 取流和登录：登录后带令牌申请播放授权，拿到只给登录用户的 1440p 源画；
// 令牌出错时照游客再取一次；没给的一档说明原因；令牌不进日志、不发给别的主机。
//
// 全部离线：带令牌的请求经 AccountFollowHttp.transport，游客的请求经
// HttpClient 的 httpClientAdapter，都换成假的回答。游客的播放授权和
// unavailable-media 照 2026-12-01 匿名取到的改写（去掉了用户、频道、IP 等字段）；
// 登录后的播放授权和主播放列表是按网页播放器的说法拼的，没有用真实账号取过。
// 令牌是假的占位符。

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:logger/logger.dart';
import 'package:simple_live_core/simple_live_core.dart';
import 'package:simple_live_core/src/common/http_client.dart';
import 'package:test/test.dart';

const _oauth = "fake-oauth-for-tests";

/// 游客的播放授权：最高 FULL_HD，1440p、4K 因为没登录不给
final _guestValue = jsonEncode({
  "authorization": {"forbidden": false, "reason": ""},
  "server_ads": true,
  "subscriber": false,
  "maximum_resolution": "FULL_HD",
  "maximum_video_bitrate_kbps": 12500,
  "maximum_resolution_reasons": {
    "QUAD_HD": ["AUTHZ_NOT_LOGGED_IN"],
    "ULTRA_HD": ["AUTHZ_NOT_LOGGED_IN"],
  },
});

/// 登录后的播放授权（假设的样子：没有不给的档）
final _loginValue = jsonEncode({
  "authorization": {"forbidden": false, "reason": ""},
  "maximum_resolution": "ULTRA_HD",
  "maximum_resolution_reasons": {},
});

String _inf(String attrs, String url) => '#EXT-X-STREAM-INF:$attrs\n$url\n';

String _avc(String id, int bandwidth, String size, int fps, String who) => _inf(
  'BANDWIDTH=$bandwidth,RESOLUTION=$size,CODECS="avc1.4D401F,mp4a.40.2",'
      'FRAME-RATE=$fps.000,STABLE-VARIANT-ID="$id",IVS-NAME="$id",'
      'IVS-VARIANT-SOURCE="transcode"',
  'https://edge.playlist.ttvnw.net/v1/playlist/$who-$id.m3u8',
);

String _transcodes(String who) =>
    _avc('1080p60', 8042999, '1920x1080', 60, who) +
    _avc('720p60', 3322199, '1280x720', 60, who) +
    _avc('480p30', 1327200, '852x480', 30, who) +
    _inf(
      'BANDWIDTH=160000,CODECS="mp4a.40.2",STABLE-VARIANT-ID="audio_only",'
          'IVS-NAME="audio_only",IVS-VARIANT-SOURCE="transcode"',
      'https://edge.playlist.ttvnw.net/v1/playlist/$who-audio_only.m3u8',
    );

/// 1440p 源画这一档（游客的主播放列表里它在 unavailable-media 里）
const _source1440 = {
  "STABLE-VARIANT-ID": "1440p60",
  "IVS_NAME": "1440p60",
  "BANDWIDTH": 9811888,
  "CODECS": "hev1.1.6.L150.90.0.0.0.0.0,mp4a.40.2",
  "RESOLUTION": "2560x1440",
  "FILTER_REASONS": [],
  "AUTHORIZATION_REASONS": ["AUTHZ_NOT_LOGGED_IN"],
  "FRAME-RATE": 60,
  "IVS-VARIANT-SOURCE": "source",
};

/// 同一档，原因只有没订阅（只给订阅者的一档）
final _subOnly1440 = {
  ..._source1440,
  "AUTHORIZATION_REASONS": ["AUTHZ_NOT_SUBSCRIBED"],
};

/// 同一档，只因为编码不给
final _codec1440 = {
  ..._source1440,
  "FILTER_REASONS": ["FR_CODEC_NOT_REQUESTED"],
  "AUTHORIZATION_REASONS": [],
};

String _unavailable(List<Object> items) =>
    '#EXT-X-SESSION-DATA:DATA-ID="com.amazon.ivs.unavailable-media",'
    'VALUE="${base64.encode(utf8.encode(jsonEncode(items)))}"\n';

/// 游客的主播放列表：最高是 1080p60 转码，1440p 源画写在 unavailable-media 里
final _guestMaster =
    '#EXTM3U\n${_unavailable([_source1440])}'
    '#EXT-X-SESSION-DATA:DATA-ID="TRANSCODESTACK",'
    'VALUE="Custom:1_Source_Max_1440p60_Total_9000000"\n'
    '${_transcodes("guest")}';

/// 登录后的主播放列表：多了 1440p 源画（HEVC）
final _loginMaster =
    '#EXTM3U\n'
    '${_inf(
      'BANDWIDTH=9811888,RESOLUTION=2560x1440,'
          'CODECS="hev1.1.6.L150.90.0.0.0.0.0,mp4a.40.2",FRAME-RATE=60.000,'
          'STABLE-VARIANT-ID="1440p60",IVS-NAME="1440p60",'
          'IVS-VARIANT-SOURCE="source"',
      'https://edge.playlist.ttvnw.net/v1/playlist/login-1440p60.m3u8',
    )}'
    '${_transcodes("login")}';

String _accessAnswer(String value) => jsonEncode({
  "data": {
    "streamPlaybackAccessToken": {"value": value, "signature": "fake-sig"},
  },
});

/// 主播放列表：按地址里的播放授权回答
String _masterFor(Uri url) {
  var value = jsonDecode(url.queryParameters["token"] ?? "{}") as Map;
  var login = value["maximum_resolution"] == "ULTRA_HD";
  return login ? _loginMaster : _guestMaster;
}

typedef _Sent = ({
  String via,
  String method,
  Uri url,
  Map<String, String> headers,
  String body,
});

/// 假的 Twitch：两条传输都记下来
class _Twitch implements HttpClientAdapter {
  final sent = <_Sent>[];

  /// 带令牌的 GQL 回这个状态码（200 时回登录后的播放授权）
  int loginStatus = 200;

  /// 带令牌时 Twitch 不认令牌，照游客给授权
  bool loginIgnored = false;

  /// 拿登录后的授权读主播放列表时回这个状态码
  int loginUsherStatus = 200;

  /// 游客的主播放列表换成这个（null 时照播放授权回答）
  String? guestMaster;

  late HttpClientAdapter _original;

  void install() {
    _original = HttpClient.instance.dio.httpClientAdapter;
    HttpClient.instance.dio.httpClientAdapter = this;
    AccountFollowHttp.transport = (channel, method, url, headers, body) async {
      sent.add((
        via: "account",
        method: method,
        url: url,
        headers: headers,
        body: body ?? "",
      ));
      if (url.host == "gql.twitch.tv") {
        if (loginStatus != 200) {
          return AccountFollowHttpResponse(
            loginStatus,
            jsonEncode({"error": "Unauthorized", "status": loginStatus}),
          );
        }
        var query = (jsonDecode(body!) as Map)["query"].toString();
        if (query.contains("currentUser")) {
          return AccountFollowHttpResponse(
            200,
            jsonEncode({
              "data": {
                "currentUser": {"login": "viewer", "displayName": "Viewer"},
              },
            }),
          );
        }
        return AccountFollowHttpResponse(
          200,
          _accessAnswer(loginIgnored ? _guestValue : _loginValue),
        );
      }
      if (url.host == "usher.ttvnw.net") {
        if (loginUsherStatus != 200) {
          return AccountFollowHttpResponse(loginUsherStatus, "[]");
        }
        return AccountFollowHttpResponse(200, _masterFor(url));
      }
      return AccountFollowHttpResponse(404, "");
    };
  }

  void uninstall() {
    HttpClient.instance.dio.httpClientAdapter = _original;
    AccountFollowHttp.transport = null;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    var bytes = requestStream == null
        ? <int>[]
        : await requestStream.expand((e) => e).toList();
    sent.add((
      via: "http",
      method: options.method,
      url: options.uri,
      headers: options.headers.map((k, v) => MapEntry(k, v.toString())),
      body: utf8.decode(bytes),
    ));
    if (options.uri.host == "gql.twitch.tv") {
      return ResponseBody.fromString(
        _accessAnswer(_guestValue),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    if (options.uri.host == "usher.ttvnw.net") {
      return ResponseBody.fromString(
        guestMaster ?? _masterFor(options.uri),
        200,
      );
    }
    return ResponseBody.fromString("not found", 404);
  }

  @override
  void close({bool force = false}) {}

  Iterable<_Sent> via(String name) => sent.where((e) => e.via == name);

  /// 带了 Authorization 的请求
  Iterable<_Sent> get withAuth => sent.where(
    (e) => e.headers.keys.any((k) => k.toLowerCase() == "authorization"),
  );
}

LiveRoomDetail _room() => LiveRoomDetail(
  roomId: "somechannel",
  title: "t",
  cover: "",
  userName: "u",
  userAvatar: "",
  online: 0,
  status: true,
  url: "https://www.twitch.tv/somechannel",
);

List<String> _names(List<LivePlayQuality> list) =>
    list.map((e) => e.quality).toList();

LivePlayQuality _quality(String name, String id) =>
    LivePlayQuality(quality: name, data: id);

void main() {
  late _Twitch twitch;
  late TwitchSite site;
  var logs = <String>[];

  setUp(() {
    twitch = _Twitch()..install();
    site = TwitchSite();
    logs = [];
    // 请求日志全开：HttpClient 会记下请求头，令牌不能出现在里面
    CoreLog.requestLogType = RequestLogType.all;
    CoreLog.onPrintLog = (Level level, String message) => logs.add(message);
  });

  tearDown(() {
    twitch.uninstall();
    CoreLog.onPrintLog = null;
    // 日志里从来没有令牌
    expect(logs.where((e) => e.contains(_oauth)), isEmpty);
  });

  group('without login', () {
    test('anonymous token and master, unchanged quality list', () async {
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list), ['1080p60', '720p60', '480p30', '仅音频']);
      expect(twitch.via("account"), isEmpty);
      expect(twitch.withAuth, isEmpty);
      var usher = twitch.sent.last.url;
      expect(usher.host, "usher.ttvnw.net");
      expect(usher.path, "/api/v2/channel/hls/somechannel.m3u8");
      expect(usher.queryParameters["supported_codecs"], "h265,h264");
      expect(usher.queryParameters["include_unavailable"], "true");
      expect(usher.queryParameters["allow_source"], "true");
    });

    test('a stale 1440p choice: closest tier, says login is needed', () async {
      var play = await site.getPlayUrls(
        detail: _room(),
        quality: _quality("1440p60(源画)", "1440p60"),
      );
      expect(play.urls, [
        'https://edge.playlist.ttvnw.net/v1/playlist/guest-1080p60.m3u8',
      ]);
      expect(play.servedQuality, '1080p60');
      expect(play.servedNote, '所选清晰度需要登录 Twitch');
    });
  });

  group('with login', () {
    setUp(() => site.token = _oauth);

    test('OAuth only to gql.twitch.tv, 1440p source listed first', () async {
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list), [
        '1440p60(源画)',
        '1080p60',
        '720p60',
        '480p30',
        '仅音频',
      ]);
      expect(list.first.data, '1440p60');
      // 都不经过会记请求头的 HttpClient
      expect(twitch.via("http"), isEmpty);
      expect(twitch.sent.map((e) => e.url.host).toList(), [
        'gql.twitch.tv',
        'usher.ttvnw.net',
      ]);
      var gql = twitch.sent.first;
      expect(gql.method, 'POST');
      expect(gql.headers['Authorization'], 'OAuth $_oauth');
      expect(gql.headers['Client-ID'], TwitchSite.kClientId);
      expect(gql.body, contains('streamPlaybackAccessToken'));
      expect(gql.body, isNot(contains(_oauth)));
      // 主播放列表用的是登录后的授权，不带令牌
      var usher = twitch.sent.last;
      expect(usher.method, 'GET');
      expect(usher.headers.keys, isNot(contains('Authorization')));
      expect(usher.url.toString(), isNot(contains(_oauth)));
      expect(usher.url.queryParameters['token'], _loginValue);
      expect(usher.url.queryParameters['supported_codecs'], 'h265,h264');
      expect(twitch.withAuth.map((e) => e.url.host).toSet(), {
        'gql.twitch.tv',
      });
    });

    test('1440p asked: plays it, nothing reported', () async {
      var play = await site.getPlayUrls(
        detail: _room(),
        quality: _quality("1440p60(源画)", "1440p60"),
      );
      expect(play.urls, [
        'https://edge.playlist.ttvnw.net/v1/playlist/login-1440p60.m3u8',
      ]);
      expect(play.servedQuality, isNull);
      expect(play.servedNote, isNull);
      // 地址里没有令牌，也没有请求头
      expect(play.urls.single, isNot(contains(_oauth)));
      expect(play.headers, isNull);
      expect(
        logs.any((e) => e.contains('请求 1440p60(源画)') && e.contains('带登录')),
        isTrue,
      );
    });

    test('token rejected (401): anonymous retry, playback goes on', () async {
      twitch.loginStatus = 401;
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list), ['1080p60', '720p60', '480p30', '仅音频']);
      expect(twitch.via("account").length, 1);
      expect(twitch.via("http").length, 2);
      expect(twitch.via("http").where((e) => e.headers.containsKey(
        'Authorization',
      )), isEmpty);
      expect(logs.any((e) => e.contains('带登录取流没成功')), isTrue);
    });

    test('token rejected (401): not sent again, a new token is', () async {
      twitch.loginStatus = 401;
      await site.getPlayQualites(detail: _room());
      expect(logs.any((e) => e.contains('5 分钟内不再带这个令牌取流')), isTrue);
      var play = await site.getPlayUrls(
        detail: _room(),
        quality: _quality("1440p60(源画)", "1440p60"),
      );
      // 第二次没有再带这个令牌，直接按游客取
      expect(twitch.via("account").length, 1);
      expect(twitch.via("http").length, 4);
      expect(play.servedNote, 'Twitch 登录未生效，所选清晰度需要登录');
      // 换了令牌（重新登录）再带
      twitch.loginStatus = 200;
      site.token = "$_oauth-new";
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list).first, '1440p60(源画)');
      expect(twitch.via("account").length, 3);
    });

    test('token rejected (401): sent again after a while', () async {
      var now = DateTime(2026, 12, 1, 12);
      site.playClock = () => now;
      twitch.loginStatus = 401;
      await site.getPlayQualites(detail: _room());
      twitch.loginStatus = 200;
      now = now.add(const Duration(minutes: 4));
      await site.getPlayQualites(detail: _room());
      expect(twitch.via("account").length, 1);
      now = now.add(const Duration(minutes: 2));
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list).first, '1440p60(源画)');
      expect(twitch.via("account").length, 3);
    });

    test('token rejected (401), then checked again and valid: sent', () async {
      twitch.loginStatus = 401;
      await site.getPlayQualites(detail: _room());
      twitch.loginStatus = 200;
      // 重新登录同一个令牌：校验通过
      var user = await site.getTokenUser(_oauth);
      expect(user.login, 'viewer');
      site.token = _oauth;
      var before = twitch.via("account").length;
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list).first, '1440p60(源画)');
      expect(twitch.via("account").length, before + 2);
    });

    test('a different token checked: the rejected one stays out', () async {
      twitch.loginStatus = 401;
      await site.getPlayQualites(detail: _room());
      twitch.loginStatus = 200;
      await site.getTokenUser("$_oauth-other");
      var before = twitch.via("account").length;
      await site.getPlayQualites(detail: _room());
      expect(twitch.via("account").length, before);
    });

    test('master refused for the login token: anonymous retry', () async {
      twitch.loginUsherStatus = 403;
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list).first, '1080p60');
      expect(twitch.via("http").length, 2);
      // 令牌没被拒绝（是主播放列表出错）：下次照样先带登录
      await site.getPlayQualites(detail: _room());
      expect(twitch.via("account").length, 4);
    });

    test('master 401 for the login token: the token is not marked', () async {
      // 主播放列表的 401 是播放授权的问题，令牌已被 GQL 认了
      twitch.loginUsherStatus = 401;
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list).first, '1080p60');
      await site.getPlayQualites(detail: _room());
      expect(twitch.via("account").length, 4);
      expect(logs.any((e) => e.contains('不再带这个令牌取流')), isFalse);
    });

    test('Twitch ignores the token: logged, no second request', () async {
      twitch.loginIgnored = true;
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list).first, '1080p60');
      expect(twitch.via("http"), isEmpty);
      expect(logs.any((e) => e.contains('仍标为未登录')), isTrue);
    });

    test('Twitch ignores the token: the play log says it was sent', () async {
      twitch.loginIgnored = true;
      await site.getPlayUrls(
        detail: _room(),
        quality: _quality("1080p60", "1080p60"),
      );
      expect(twitch.withAuth, isNotEmpty);
      var master = logs.firstWhere((e) => e.startsWith('Twitch 取流 '));
      var line = logs.lastWhere((e) => e.startsWith('Twitch 取流：请求'));
      for (var e in [master, line]) {
        expect(e, contains('带登录（未生效）'));
        expect(e, isNot(contains('游客')));
      }
    });

    test('listed with login, login fails at play time: reason given', () async {
      var list = await site.getPlayQualites(detail: _room());
      twitch.loginStatus = 401;
      var play = await site.getPlayUrls(detail: _room(), quality: list.first);
      expect(play.urls, [
        'https://edge.playlist.ttvnw.net/v1/playlist/guest-1080p60.m3u8',
      ]);
      expect(play.servedQuality, '1080p60');
      expect(play.servedNote, 'Twitch 登录未生效，所选清晰度需要登录');
    });

    test('picture-in-picture: HEVC source swapped for H.264', () async {
      var play = await site.getAvPlayerUrls(
        detail: _room(),
        quality: _quality("1440p60(源画)", "1440p60"),
      );
      expect(play!.urls, [
        'https://edge.playlist.ttvnw.net/v1/playlist/login-1080p60.m3u8',
      ]);
      expect(play.servedQuality, '1080p60');
      expect(play.servedNote, '画中画不支持 HEVC 编码，已改用 H.264 编码的一档');
    });

    test('picture-in-picture: H.264 tier unchanged', () async {
      var play = await site.getAvPlayerUrls(
        detail: _room(),
        quality: _quality("720p60", "720p60"),
      );
      expect(play!.urls.single, endsWith('login-720p60.m3u8'));
      expect(play.servedQuality, isNull);
    });

    test('getTokenUser: OAuth through the account transport', () async {
      var user = await site.getTokenUser(_oauth);
      expect(user.login, 'viewer');
      expect(twitch.via("http"), isEmpty);
      expect(twitch.sent.single.headers['Authorization'], 'OAuth $_oauth');
      twitch.loginStatus = 401;
      expect(
        () => site.getTokenUser(_oauth),
        throwsA(
          isA<CoreError>().having(
            (e) => e.message,
            'message',
            'Twitch 令牌无效或已过期',
          ),
        ),
      );
    });
  });

  // 关了“播放时使用登录账号”：取清晰度、取地址、画中画都按游客，令牌一次也不发
  group('play login switch off', () {
    setUp(() {
      site.token = _oauth;
      PlayLogin.enabled = false;
    });
    tearDown(() => PlayLogin.enabled = true);

    void expectGuestOnly() {
      expect(twitch.via("account"), isEmpty);
      expect(twitch.withAuth, isEmpty);
      for (var e in twitch.sent) {
        expect(e.url.toString(), isNot(contains(_oauth)));
        expect(e.body, isNot(contains(_oauth)));
        if (e.url.host == "usher.ttvnw.net") {
          expect(e.url.queryParameters['token'], _guestValue);
        }
      }
      expect(logs.where((e) => e.contains('带登录')), isEmpty);
    }

    test('quality list: guest requests, the log says the switch is off',
        () async {
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list), ['1080p60', '720p60', '480p30', '仅音频']);
      expect(twitch.sent.map((e) => e.url.host).toList(), [
        'gql.twitch.tv',
        'usher.ttvnw.net',
      ]);
      expectGuestOnly();
      expect(
        logs.any((e) => e.contains('Twitch 取流') && e.contains('开关关闭')),
        isTrue,
      );
    });

    test('1440p from an older list: the switch note, no login text', () async {
      var play = await site.getPlayUrls(
        detail: _room(),
        quality: _quality("1440p60(源画)", "1440p60"),
      );
      expect(play.urls.single, endsWith('guest-1080p60.m3u8'));
      expect(play.servedQuality, '1080p60');
      expect(play.servedNote, PlayLogin.offNote);
      expectGuestOnly();
      expect(
        logs.any((e) => e.contains('请求 1440p60(源画)') && e.contains('开关关闭')),
        isTrue,
      );
    });

    test('picture-in-picture: guest too', () async {
      var play = await site.getAvPlayerUrls(
        detail: _room(),
        quality: _quality("1440p60(源画)", "1440p60"),
      );
      expect(play!.urls.single, endsWith('guest-1080p60.m3u8'));
      expect(play.servedNote, PlayLogin.offNote);
      expectGuestOnly();
    });

    test('without a login the guest note stays', () async {
      site.token = "";
      var play = await site.getPlayUrls(
        detail: _room(),
        quality: _quality("1440p60(源画)", "1440p60"),
      );
      expect(play.servedNote, '所选清晰度需要登录 Twitch');
      expect(logs.where((e) => e.contains('开关关闭')), isEmpty);
    });

    // 游客取到的列表里这一档只因为没订阅不给：订阅了的用户关着开关时，
    // 说的是开关，不是去订阅
    test('a sub-only tier: the switch note, not the subscribe text', () async {
      twitch.guestMaster = '#EXTM3U\n${_unavailable([_subOnly1440])}'
          '${_transcodes("guest")}';
      var asked = _quality("1440p60(源画)", "1440p60");
      var play = await site.getPlayUrls(detail: _room(), quality: asked);
      expect(play.servedQuality, '1080p60');
      expect(play.servedNote, PlayLogin.offNote);
      expectGuestOnly();
      // 没登录时照旧说要订阅
      site.token = "";
      play = await site.getPlayUrls(detail: _room(), quality: asked);
      expect(play.servedNote, '所选清晰度需要订阅该频道');
    });

    test('a codec reason is not about the login: the codec text', () async {
      twitch.guestMaster = '#EXTM3U\n${_unavailable([_codec1440])}'
          '${_transcodes("guest")}';
      var play = await site.getPlayUrls(
        detail: _room(),
        quality: _quality("1440p60(源画)", "1440p60"),
      );
      expect(play.servedNote, '暂不支持所选清晰度的视频编码');
    });

    test('switched back on: the login is used again', () async {
      PlayLogin.enabled = true;
      var list = await site.getPlayQualites(detail: _room());
      expect(_names(list).first, '1440p60(源画)');
      expect(twitch.via("account").length, 2);
    });
  });

  group('parsers', () {
    test('token gate: not logged in for QUAD_HD and ULTRA_HD', () {
      var gate = TwitchTokenGate.parse(_guestValue);
      expect(gate.maxResolution, 'FULL_HD');
      expect(gate.reasons['QUAD_HD'], ['AUTHZ_NOT_LOGGED_IN']);
      expect(gate.notLoggedIn, isTrue);
      expect(gate.toString(), contains('QUAD_HD: AUTHZ_NOT_LOGGED_IN'));
      expect(TwitchTokenGate.parse(_loginValue).notLoggedIn, isFalse);
      expect(TwitchTokenGate.parse('not json').maxResolution, '');
    });

    test('unavailable-media: tier, codec and reasons', () {
      var hidden = parseTwitchUnavailableMedia(
        _unavailable([
          _source1440,
          {
            "STABLE-VARIANT-ID": "ertmpaudio1",
            "IVS_NAME": "ertmpaudio1",
            "CODECS": "mp4a.40.2",
            "FILTER_REASONS": ["FR_AUDIO_DISALLOWED"],
            "AUTHORIZATION_REASONS": [],
          },
        ]),
      );
      expect(hidden.map((e) => e.id).toList(), ['1440p60', 'ertmpaudio1']);
      expect(hidden.first.source, isTrue);
      expect(hidden.first.codecs, startsWith('hev1'));
      expect(hidden.first.reasons, ['AUTHZ_NOT_LOGGED_IN']);
      expect(hidden.last.reasons, ['FR_AUDIO_DISALLOWED']);
    });

    test('unavailable-media missing or broken: empty', () {
      expect(parseTwitchUnavailableMedia('#EXTM3U\n'), isEmpty);
      expect(
        parseTwitchUnavailableMedia(
          '#EXT-X-SESSION-DATA:DATA-ID="com.amazon.ivs.unavailable-media",'
          'VALUE="%%%"\n',
        ),
        isEmpty,
      );
    });
  });
}
